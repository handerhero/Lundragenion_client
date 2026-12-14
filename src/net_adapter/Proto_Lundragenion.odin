package net_adapter

import "core:fmt"
import "../../network"
import proto "../../protocol/lundragenion"

@(private = "file")
L1_Translator_State :: struct {
    reg:        proto.Net_Registry,
    ids:        proto.Core_Packet_Ids,
    tx_scratch: [dynamic]byte,
}

translator_lundragenion :: proc() -> Protocol_Translator {
    return Protocol_Translator{
        standard      = .Lundragenion_V1,
        transport     = .UDP,
        user_ctx      = new(L1_Translator_State),
        init_proto    = l1_init,
        destroy_proto = l1_destroy,
        on_recv       = l1_translate_in,
        on_send       = l1_translate_out,
    }
}

@(private = "file")
l1_init :: proc(
user_ctx: rawptr,
chunk_codec: Chunk_Codec_Hooks,
out_channels: []network.Channel_Config,
) -> (ch_count: int, auth_cfg: Auth_Wire_Config, ok: bool) {
    st := (^L1_Translator_State)(user_ctx)
    if st == nil do return 0, {}, false

    p_codec := proto.Chunk_Codec_Hooks{
        max_encoded_bytes = chunk_codec.max_encoded_bytes,
        alloc_scratch     = chunk_codec.alloc_scratch,
        free_scratch      = chunk_codec.free_scratch,
        encode_blocks     = chunk_codec.encode_blocks,
        decode_blocks     = chunk_codec.decode_blocks,
    }
    if !proto.net_registry_init(&st.reg, p_codec) do return 0, {}, false
    if !proto.op_resolve_core_packet_ids(&st.reg, &st.ids) {
        proto.net_registry_exit(&st.reg)
        return 0, {}, false
    }
    st.tx_scratch = make([dynamic]byte, 0, 2048)

    ch_count = min(len(st.reg.ch_specs), len(out_channels))
    for i in 0 ..< ch_count {
        s := st.reg.ch_specs[i]
        out_channels[i] = network.Channel_Config{
            id                   = u8(s.id),
            reliable             = s.reliable,
            ordered              = s.ordered,
            priority             = s.priority,
            bandwidth_budget_bps = s.bandwidth_budget_bps,
        }
    }

    auth_cfg = Auth_Wire_Config{
        enabled           = true,
        protocol_version  = proto.PROTOCOL_VERSION,
        protocol_hash     = proto.PROTOCOL_HASH,
        auth_channel      = proto.op_packet_channel(&st.reg, st.ids.auth_hello),
        id_auth_hello     = u16(st.ids.auth_hello),
        id_auth_challenge = u16(st.ids.auth_challenge),
        id_auth_join      = u16(st.ids.auth_join),
        id_join_reject    = u16(st.ids.join_reject),
        decode_join_reject = proc(body: []byte) -> (string, bool) {
            p, d_ok := proto.decode_Packet_Join_Reject(body)
            return p.reason, d_ok
        },
    }
    return ch_count, auth_cfg, true
}

@(private = "file")
l1_destroy :: proc(user_ctx: rawptr) {
    st := (^L1_Translator_State)(user_ctx)
    if st == nil do return
    proto.net_registry_exit(&st.reg)
    delete(st.tx_scratch)
    free(st)
}

@(private = "file")
to_slot_data :: #force_inline proc "contextless" (s: proto.Item_Slot) -> Item_Slot_Data {
    return {item_id = s.item_id, count = s.count, durability = s.durability, meta = s.meta}
}

@(private = "file")
to_materia_data :: #force_inline proc "contextless" (m: proto.Wire_Materia) -> Materia_Data {
    return {m.mass, m.density, m.rigidity, m.elasticity, m.form_factor, m.mana_conduct}
}

@(private = "file")
l1_translate_in :: proc(user_ctx: rawptr, channel: u8, payload: []byte, rx: Translator_Emit_Ctx) -> bool {
    st := (^L1_Translator_State)(user_ctx)
    pid, body, ok := proto.op_read_packet_id(payload)
    if !ok || !proto.op_packet_allowed(&st.reg, pid, .From_Server) do return false

    ctx := &st.reg.codec_ctx
    switch pid {
    case st.ids.join_accept:
        p, d_ok := proto.decode_Packet_Join_Accept(body, ctx)
        if !d_ok do return false
        rx.rules.world = World_Rules{min_chunk_y = p.min_chunk_y, max_chunk_y = p.max_chunk_y, sea_level = p.sea_level}
        rx.rules.physics = Physics_Rules{
            gravity = p.gravity, terminal_vel = p.terminal_vel, ground_friction = p.ground_friction,
            air_control = p.air_control, air_horiz_drag = p.air_horiz_drag, jump_speed = p.jump_speed,
            walk_speed = p.walk_speed, run_speed = p.run_speed, eye_height = p.eye_height,
        }
        rx.emit_event(rx.adapter, Event_Session_Ready{standard = .Lundragenion_V1, world = rx.rules.world, physics = rx.rules.physics})
        rx.emit_event(rx.adapter, Event_Join_Accepted{entity_id = p.entity_id})

    case st.ids.join_reject:
        p, d_ok := proto.decode_Packet_Join_Reject(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Join_Reject(&p)
        fmt.eprintfln("[net_adapter] Сервер отклонил подключение: %s", p.reason)
        rx.emit_event(rx.adapter, Event_Disconnected{})

    case st.ids.spawn:
        p, d_ok := proto.decode_Packet_Spawn(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Entity_Spawn{
            entity_id = p.entity_id, entity_type = p.entity_type,
            pos_blocks = op_i64_quants_to_blocks(p.pos[0], p.pos[1], p.pos[2]),
        })

    case st.ids.move:
        p, d_ok := proto.decode_Packet_Move(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Entity_Move{
            entity_id = p.entity_id,
            pos_blocks = op_i64_quants_to_blocks(p.pos[0], p.pos[1], p.pos[2]),
        })

    case st.ids.despawn:
        p, d_ok := proto.decode_Packet_Despawn(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Entity_Despawn{entity_id = p.entity_id, reason = p.reason})

    case st.ids.chat:
        p, d_ok := proto.decode_Packet_Chat(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Chat(&p)
        rx.emit_chat(rx.adapter, p.message)

    case st.ids.chunk:
        p, d_ok := proto.decode_Packet_Chunk(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Chunk(&p)
        rx.emit_chunk(rx.adapter, p.coord, p.blocks)

    case st.ids.chunk_4d:
        p, d_ok := proto.decode_Packet_Chunk_4D(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Chunk_4D(&p)
        rx.emit_chunk_4d(rx.adapter, p.coord, p.blocks)

    case st.ids.client_frame_4d:
        p, d_ok := proto.decode_Packet_Client_Frame_4D(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Client_Frame_4D{
            face = p.face, rot90 = p.rot90, w_sheet = p.w_sheet, origin_x = p.origin_x, origin_z = p.origin_z,
        })

    case st.ids.stats_sync:
        p, d_ok := proto.decode_Packet_Stats_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Stats_Sync{
            entity_id = p.entity_id,
            stats = {
                hp = p.stats.hp, max_hp = p.stats.max_hp, stamina = p.stats.stamina, max_stamina = p.stats.max_stamina,
                hunger = p.stats.hunger, max_hunger = p.stats.max_hunger, oxygen = p.stats.oxygen, max_oxygen = p.stats.max_oxygen,
                level = p.stats.level, xp = p.stats.xp,
            },
        })

    case st.ids.inventory_sync:
        p, d_ok := proto.decode_Packet_Inventory_Sync(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Inventory_Sync(&p)
        exts_tmp  := make([]Inventory_Ext_Data, len(p.extensions), context.temp_allocator)
        slots_tmp := make([]Item_Slot_Data, len(p.slots), context.temp_allocator)
        for e, i in p.extensions {
            exts_tmp[i] = {e.id, u8(e.kind), e.flags, e.priority, e.slot_offset, e.slot_count, e.slot_cap}
        }
        for s, i in p.slots do slots_tmp[i] = to_slot_data(s)
        rx.emit_inv_sync(rx.adapter, p.selected_ext, p.selected_local, exts_tmp, slots_tmp)

    case st.ids.inventory_slot:
        p, d_ok := proto.decode_Packet_Inventory_Slot_Update(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Inventory_Slot{slot = p.slot, item = to_slot_data(p.item)})

    case st.ids.item_def_sync:
        p, d_ok := proto.decode_Packet_Item_Def_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Item_Def_Sync{def = Wire_Item_Def_Data{
            id = p.id, max_stack = p.max_stack, slot_tags = p.slot_tags, material_id = p.material_id,
            place_block = p.place_block, dig_power = p.dig_power, dig_tier = p.dig_tier,
            backpack_slots = p.backpack_slots, artifact_slots_bonus = p.artifact_slots_bonus, base_phenomena = p.base_phenomena,
        }})

    case st.ids.item_def_name:
        p, d_ok := proto.decode_Packet_Item_Def_Name(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Item_Def_Name(&p)
        rx.emit_item_name(rx.adapter, p.id, p.name)

    case st.ids.material_def_sync:
        p, d_ok := proto.decode_Packet_Material_Def_Sync(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Material_Def_Sync(&p)
        rx.emit_mat_def(rx.adapter, p.id, p.name, p.raw)

    case st.ids.blueprint_def_sync:
        p, d_ok := proto.decode_Packet_Blueprint_Def_Sync(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Blueprint_Def_Sync(&p)
        ingr_tmp := make([]Wire_Blueprint_Ingr_Data, len(p.ingredients), context.temp_allocator)
        for g, i in p.ingredients do ingr_tmp[i] = {g.item_id, g.count}
        rx.emit_bp_def(rx.adapter, p.id, u8(p.min_depth), p.result_item_id, p.result_count, p.name, ingr_tmp)

    case st.ids.catalog_sync_done:
        p, d_ok := proto.decode_Packet_Catalog_Sync_Done(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Catalog_Sync_Done{p.total_items, p.total_materials, p.total_blueprints})

    case st.ids.artifice_report:
        p, d_ok := proto.decode_Packet_Artifice_Report(body, ctx)
        if !d_ok do return false
        ev := Event_Artifice_Report{
            is_preview = p.is_preview, outcome = u8(p.outcome), breached_axes = p.breached_axes,
            clean_probability = p.clean_probability, result_slot = to_slot_data(p.result_slot),
            collapsed_haar = p.collapsed_haar, axis_sigmas = p.axis_sigmas, phenomena = p.phenomena,
        }
        for i in 0 ..< 4 {
            ev.compasses[i] = {p.compasses[i].radius, p.compasses[i].angle_deg, p.compasses[i].blur_half_deg}
        }
        rx.emit_event(rx.adapter, ev)

    case st.ids.crafted_instance_sync:
        p, d_ok := proto.decode_Packet_Crafted_Instance_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Crafted_Instance_Sync{
            instance_id = p.instance_id, base_item_id = p.base_item_id, depth = u8(p.depth),
            outcome = u8(p.outcome), max_durability = p.max_durability,
            dig_power_mult = p.dig_power_mult, phenomena = p.phenomena,
        })

    case st.ids.character_sheet_sync:
        p, d_ok := proto.decode_Packet_Character_Sheet_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Character_Sheet_Sync{
            entity_id = p.entity_id, equipped_phenomena = p.equipped_phenomena,
            armor = p.armor, poise_damping = p.poise_damping, melee_power = p.melee_power,
            armor_cleave = p.armor_cleave, attack_speed_mult = p.attack_speed_mult, equip_load = p.equip_load,
            mana_conductivity = p.mana_conductivity, mana_reserve_bonus = p.mana_reserve_bonus,
            cast_speed_mult = p.cast_speed_mult, elemental_ward = p.elemental_ward, life_leech = p.life_leech,
            dig_power = p.dig_power, dig_tier = p.dig_tier,
            unlocked_artifact_slots = p.unlocked_artifact_slots, unlocked_backpack_slots = p.unlocked_backpack_slots,
            crafts_total = p.crafts_total, crafts_pure = p.crafts_pure,
            blocks_mined = p.blocks_mined, blocks_placed = p.blocks_placed,
        })

    case st.ids.block_mining_progress:
        p, d_ok := proto.decode_Packet_Block_Mining_Progress(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Block_Mining_Progress{
            entity_id = p.entity_id, coord = {p.coord.x, p.coord.y, p.coord.z, p.coord.w},
            progress = p.progress, active = p.active,
        })

    case st.ids.block_delta:
        p, d_ok := proto.decode_Packet_Block_Delta(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Block_Delta{
            coord = {p.coord.x, p.coord.y, p.coord.z, p.coord.w}, new_block = p.new_block,
        })

    case st.ids.block_batch_delta:
        p, d_ok := proto.decode_Packet_Block_Batch_Delta(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Block_Batch_Delta(&p)
        tmp := make([]Event_Block_Delta, len(p.deltas), context.temp_allocator)
        for d, i in p.deltas do tmp[i] = {coord = {d.coord.x, d.coord.y, d.coord.z, d.coord.w}, new_block = d.new_block}
        rx.emit_blk_batch(rx.adapter, tmp)

    case st.ids.chest_open:
        p, d_ok := proto.decode_Packet_Chest_Open(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Chest_Open(&p)
        slots_tmp := make([]Item_Slot_Data, len(p.slots), context.temp_allocator)
        for s, i in p.slots do slots_tmp[i] = to_slot_data(s)
        rx.emit_chest_open(rx.adapter, {p.coord.x, p.coord.y, p.coord.z, p.coord.w}, u8(p.kind), p.is_paired, slots_tmp)

    case st.ids.chest_slot:
        p, d_ok := proto.decode_Packet_Chest_Slot_Update(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Chest_Slot_Update{
            coord = {p.coord.x, p.coord.y, p.coord.z, p.coord.w},
            chest_slot = p.chest_slot, item = to_slot_data(p.item),
        })

    case st.ids.entity_materia_sync:
        p, d_ok := proto.decode_Packet_Entity_Materia_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Entity_Materia_Sync{
            entity_id = p.entity_id, kind_mask = p.kind_mask, materia = to_materia_data(p.materia),
        })

    case st.ids.entity_morphology_sync:
        p, d_ok := proto.decode_Packet_Entity_Morphology_Sync(body, ctx)
        if !d_ok do return false
        defer proto.destroy_Packet_Entity_Morphology_Sync(&p)
        soma := Soma_Data{
            p.soma.mass, p.soma.volume, p.soma.avg_rigidity, p.soma.avg_mana_cond,
            p.soma.vital_sum, p.soma.manip_sum, p.soma.loco_sum, p.soma.perc_sum, p.soma.neural_cost, p.soma.hands,
        }
        parts_tmp := make([]Body_Part_Data, len(p.parts), context.temp_allocator)
        for pt, i in p.parts {
            parts_tmp[i] = {u8(pt.kind), pt.equip_hands, pt.vital, pt.manip, pt.loco, pt.perc, pt.neural_cost, to_materia_data(pt.materia)}
        }
        rx.emit_morph_sync(rx.adapter, p.entity_id, p.soul_id, soma, parts_tmp)

    case st.ids.soul_state_sync:
        p, d_ok := proto.decode_Packet_Soul_State_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Soul_State_Sync{
            soul_id = p.soul_id,
            anima = {p.anima.will, p.anima.aether, p.anima.proj_range, p.anima.stability, p.anima.adapt},
            host_entity = p.host_entity, is_native_host = p.is_native_host,
            linked_materia = p.linked_materia, linked_count = p.linked_count, mana = p.mana, max_mana = p.max_mana,
        })

    case st.ids.body_hit_event:
        p, d_ok := proto.decode_Packet_Body_Hit_Event(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Body_Hit_Event{
            target_entity = p.target_entity, attacker_id = p.attacker_id, part_index = p.part_index,
            ricochet = p.ricochet, part_severed = p.part_severed, damage = p.damage, penetration = p.penetration,
        })

    case st.ids.vessel_state_sync:
        p, d_ok := proto.decode_Packet_Vessel_State_Sync(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Vessel_State_Sync{
            entity_id = p.entity_id, max_payload_kg = p.max_payload_kg, cargo_mass_kg = p.cargo_mass_kg,
            submersion = p.submersion, floats = p.floats,
        })

    case st.ids.exercise_state:
        p, d_ok := proto.decode_Packet_Exercise_State(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Exercise_State{
            entity_id = p.entity_id, kind = u8(p.kind), active = p.active,
            fatigue = p.fatigue, efficiency = p.efficiency,
        })

    case st.ids.training_progress:
        p, d_ok := proto.decode_Packet_Training_Progress(body, ctx)
        if !d_ok do return false
        rx.emit_event(rx.adapter, Event_Training_Progress{
            entity_id = p.entity_id, max_stamina_gain = p.max_stamina_gain,
            total_max_stamina = p.total_max_stamina, fatigue = p.fatigue,
            branch = p.branch, branch_skill = p.branch_skill,
            limb_kind = u8(p.limb_kind), limb_delta = p.limb_delta,
        })
    }
    return true
}

@(private = "file")
l1_pack_send :: proc(
st: ^L1_Translator_State,
pid: proto.Packet_Id,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^proto.Codec_Context) -> bool,
tx: Translator_Send_Ctx,
) {
    wire, ch, ok := proto.packet_pack(&st.reg, &st.tx_scratch, pid, pkt, encode_fn)
    if ok do tx.send_wire(tx.adapter, ch, wire)
}

@(private = "file")
l1_translate_out :: proc(user_ctx: rawptr, cmd: Client_Cmd, tx: Translator_Send_Ctx) {
    st := (^L1_Translator_State)(user_ctx)
    switch c in cmd {
    case Cmd_Player_Move:
        l1_pack_send(st, st.ids.move, proto.Packet_Move{
            entity_id = c.entity_id, pos = op_blocks_to_i64_quants(c.pos_blocks),
        }, proto.encode_Packet_Move, tx)

    case Cmd_Request_Chunk:
        l1_pack_send(st, st.ids.chunk_request, proto.Packet_Need_Chunk{
            x = c.coord.x, y = c.coord.y, z = c.coord.z,
        }, proto.encode_Packet_Need_Chunk, tx)

    case Cmd_Request_Chunk_4D:
        l1_pack_send(st, st.ids.chunk_request_4d, proto.Packet_Need_Chunk_4D{
            x = c.coord.x, y = c.coord.y, z = c.coord.z, w = c.coord.w,
        }, proto.encode_Packet_Need_Chunk_4D, tx)

    case Cmd_Chat:
        l1_pack_send(st, st.ids.chat, proto.Packet_Chat{message = c.message}, proto.encode_Packet_Chat, tx)

    case Cmd_Select_Slot:
        l1_pack_send(st, st.ids.select_slot, proto.Packet_Select_Slot{
            ext_id = c.ext_id, local_slot = c.local_slot,
        }, proto.encode_Packet_Select_Slot, tx)

    case Cmd_Inventory_Action:
        l1_pack_send(st, st.ids.inventory_action, proto.Packet_Inventory_Action{
            action = proto.Inventory_Action(c.action), src_slot = c.src_slot, dst_slot = c.dst_slot, count = c.count,
        }, proto.encode_Packet_Inventory_Action, tx)

    case Cmd_View_Distance:
        l1_pack_send(st, st.ids.view_radius, proto.Packet_Distance_Of_Max_Visibility_Update{
            new_radius = c.radius,
        }, proto.encode_Packet_Distance_Of_Max_Visibility_Update, tx)

    case Cmd_Artifice_Synthesize:
        l1_pack_send(st, st.ids.artifice_synthesize, proto.Packet_Artifice_Synthesize{
            depth = proto.Artifice_Depth(c.depth), preview_only = c.preview_only, target_item_id = c.target_item_id,
        }, proto.encode_Packet_Artifice_Synthesize, tx)

    case Cmd_Block_Action:
        l1_pack_send(st, st.ids.block_action, proto.Packet_Block_Action{
            action = proto.Block_Interact_Action(c.action),
            coord = {c.coord[0], c.coord[1], c.coord[2], c.coord[3]},
            face = proto.Block_Face(c.face), yaw_facing = proto.Facing_4(c.yaw_facing), dt = c.dt,
        }, proto.encode_Packet_Block_Action, tx)

    case Cmd_Chest_Action:
        l1_pack_send(st, st.ids.chest_action, proto.Packet_Chest_Action{
            coord = {c.coord[0], c.coord[1], c.coord[2], c.coord[3]},
            action = proto.Chest_Action_Kind(c.action),
            chest_slot = c.chest_slot, player_slot = c.player_slot, to_player = c.to_player, count = c.count,
        }, proto.encode_Packet_Chest_Action, tx)

    case Cmd_Soul_Action:
        l1_pack_send(st, st.ids.soul_action, proto.Packet_Soul_Action{
            action = proto.Soul_Action_Kind(c.action), target_entity = c.target_entity,
            target_pos = op_blocks_to_i64_quants(c.target_pos),
            impulse_vec = c.impulse_vec, param_slot = c.param_slot,
        }, proto.encode_Packet_Soul_Action, tx)

    case Cmd_Exercise_Command:
        l1_pack_send(st, st.ids.exercise_command, proto.Packet_Exercise_Command{
            kind = proto.Exercise_Kind(c.kind), start = c.start,
        }, proto.encode_Packet_Exercise_Command, tx)
    }
}