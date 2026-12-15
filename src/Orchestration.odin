package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "../AspidTS/aspid_core"
import "../AspidTS/aspid_tasks"
import glfw "vendor:glfw"

import ck "chunk"
import "engine_math"
import "gui"
import "input"
import "net_adapter"
import "physics"
import "registers"
import "render"
import "world_client"

// ============================================================================
// [Orchestration :: Профилировщик и диагностика]
// ============================================================================

@(deferred_in_out=_orch_prof_scope_end)
orch_prof_scope :: proc(p: ^Profiler, sec: Prof_Section) -> time.Tick {
    return time.tick_now()
}

_orch_prof_scope_end :: proc(p: ^Profiler, sec: Prof_Section, start: time.Tick) {
    op_prof_record(p, sec, time.tick_since(start))
}

orch_prof_print_startup :: proc(p: ^Profiler) {
    fmt.println("=== [prof] Время инициализации ===")
    total := 0.0
    for st in Prof_Startup {
        ms := p.startup_ms[st]
        total += ms
        fmt.printfln("  %-16s %8.2f ms", PROF_STARTUP_NAMES[st], ms)
    }
    fmt.printfln("  %-16s %8.2f ms", "TOTAL INIT", total)
}

orch_prof_print_summary :: proc(p: ^Profiler) {
    if p.frame_count == 0 do return
    frame_total := max(p.entries[.Frame_Total].total_ms, 1e-6)
    fmt.printfln("\n=== [prof] Сводка за %d кадров ===", p.frame_count)
    fmt.println("  Секция            | Avg (ms) | Max (ms) |   %   | Total (ms) | Calls")
    fmt.println("  ------------------+----------+----------+-------+------------+---------")
    for sec in Prof_Section {
        e := &p.entries[sec]
        avg_sess := e.total_ms / f64(p.frame_count)
        pct := (e.total_ms / frame_total) * 100.0
        fmt.printfln("  %-17s | %8.3f | %8.3f | %4.1f%% | %10.2f | %d",
        PROF_SECTION_NAMES[sec], avg_sess, e.max_ms, pct, e.total_ms, e.total_calls)
    }
}

// ============================================================================
// [Orchestration :: Ввод, физика, GUI и сеть кадра]
// ============================================================================

orch_handle_render_toggles :: proc(client: ^Client) {
    f4_down := input.op_input_key_down(&client.input, glfw.KEY_F4)
    if f4_down && !client.rt_key_prev {
        client.render_state.rt_enabled = !client.render_state.rt_enabled
        fmt.printfln("[render] Трассировка лучей: %s", "ВКЛ" if client.render_state.rt_enabled else "ВЫКЛ")
    }
    client.rt_key_prev = f4_down

    f6_down := input.op_input_key_down(&client.input, glfw.KEY_F6)
    if f6_down && !client.ao_key_prev {
        client.render_state.ao_enabled = !client.render_state.ao_enabled
        fmt.printfln("[render] Ambient Occlusion: %s", "ВКЛ" if client.render_state.ao_enabled else "ВЫКЛ")
    }
    client.ao_key_prev = f6_down
}

orch_known_server_load :: proc(host: string, port: int) -> (pub: [32]u8, found: bool) {
    raw, ok := res_known_servers_read()
    if !ok do return {}, false
    return op_find_known_server(string(raw), fmt.tprintf("%s:%d", host, port))
}

orch_known_server_save :: proc(host: string, port: int, pub: [32]u8) {
    existing, _ := res_known_servers_read()
    hex_buf: [64]u8
    hex  := op_32_to_hex(pub, hex_buf[:])
    line := fmt.tprintf("%s:%d %s\n", host, port, hex)
    full := strings.concatenate({string(existing), line}, context.temp_allocator)
    res_known_servers_write(transmute([]u8)full)
}

orch_handle_flight_toggle :: proc(client: ^Client, space_down: bool, now: f64) {
    if client.input.mouse.cursor_unlocked {
        client.space_was_down = false
        client.fly_key_prev = false
        return
    }

    f_down := input.op_input_key_down(&client.input, glfw.KEY_F)
    toggled := f_down && !client.fly_key_prev
    client.fly_key_prev = f_down

    if space_down && !client.space_was_down {
        if client.space_last_press > 0 && (now - client.space_last_press) <= FLY_DOUBLE_TAP_SEC {
            toggled = true
            client.space_last_press = 0
        } else {
            client.space_last_press = now
        }
    }
    client.space_was_down = space_down

    if toggled {
        client.is_flying = !client.is_flying
        if client.is_flying {
            client.player_body.flags |= physics.FLAG_FLYING
            client.player_body.vel.y = 0
        } else {
            client.player_body.flags &~= physics.FLAG_FLYING
        }
        fmt.printfln("[client] Полёт: %s", "ВКЛ" if client.is_flying else "ВЫКЛ")
    }
}

orch_step_player_physics :: proc(client: ^Client, wish: [3]f64, jump, descend, sprint: bool, dt: f64) -> (stepped: bool) {
    orch_prof_scope(&client.prof, .Physics)
    sim := physics.Sim_Params{
        gravity           = client.phys_rules.gravity         if client.phys_rules.gravity > 0         else physics.DEFAULT_GRAVITY,
        terminal_velocity = client.phys_rules.terminal_vel    if client.phys_rules.terminal_vel > 0    else physics.DEFAULT_TERMINAL_VELOCITY,
        ground_friction   = client.phys_rules.ground_friction if client.phys_rules.ground_friction > 0 else physics.DEFAULT_GROUND_FRICTION,
        air_control       = client.phys_rules.air_control     if client.phys_rules.air_control > 0     else physics.DEFAULT_AIR_CONTROL,
        air_horiz_drag    = client.phys_rules.air_horiz_drag  if client.phys_rules.air_horiz_drag > 0  else physics.AIR_HORIZ_DRAG,
        jump_speed        = client.phys_rules.jump_speed      if client.phys_rules.jump_speed > 0      else physics.DEFAULT_JUMP_SPEED,
    }
    walk := client.phys_rules.walk_speed if client.phys_rules.walk_speed > 0 else physics.DEFAULT_WALK_SPEED
    run  := client.phys_rules.run_speed  if client.phys_rules.run_speed > 0  else physics.DEFAULT_RUN_SPEED
    max_speed := run if sprint else walk

    client.physics_accumulator += dt
    steps := 0
    for client.physics_accumulator >= physics.PHYSICS_DT && steps < physics.MAX_PHYSICS_STEPS_PER_FRAME {
        if client.is_flying {
            client.player_body.flags |= physics.FLAG_FLYING
            wish_3d := [3]f64{wish.x, (1.0 if jump else 0.0) - (1.0 if descend else 0.0), wish.z}
            if len_sq := wish_3d.x * wish_3d.x + wish_3d.y * wish_3d.y + wish_3d.z * wish_3d.z; len_sq > 1e-6 {
                wish_3d /= math.sqrt(len_sq)
            }
            fly_speed := physics.DEFAULT_FLY_FAST_SPEED if sprint else physics.DEFAULT_FLY_SPEED
            physics.body_accelerate_fly(&client.player_body, wish_3d, fly_speed, physics.DEFAULT_FLY_ACCEL, physics.PHYSICS_DT)
        } else {
            client.player_body.flags &~= physics.FLAG_FLYING
            physics.body_accelerate(&client.player_body, wish, max_speed, PLAYER_ACCEL, sim.air_control, physics.PHYSICS_DT)
            if jump do physics.body_jump(&client.player_body, sim.jump_speed)
        }
        physics.body_step(&client.player_body, &client.world.solid, sim, physics.PHYSICS_DT)
        client.physics_accumulator -= physics.PHYSICS_DT
        steps += 1
    }
    return steps > 0
}

orch_queue_player_entity_draw :: proc(client: ^Client, world_pos, cam_pos: [3]f64, forward: [4]f32) {
    mem_client_clear_entity_draws(client)
    if cmd, ok := op_build_player_entity_cmd(world_pos, cam_pos, forward, client.camera_mode, client.player_model_verts); ok {
        mem_client_push_entity_draw(client, cmd)
    }
    if client.player_model_verts > 0 {
        for _, re in client.remote_entities {
            if cmd, ok := op_build_player_entity_cmd(re.pos_blocks, cam_pos, {0, 0, 1, 0}, .Third_Person_Back, client.player_model_verts); ok {
                mem_client_push_entity_draw(client, cmd)
            }
        }
    }
}

orch_send_gui_net_events :: proc(client: ^Client) {
    for ev in gui.gui_events(&client.gui) {
        switch ev.kind {
        case .None, .Button_Click:
        case .Select_Hotbar_Slot:
            client.inv_selected_local = ev.src_slot
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Select_Slot{
                ext_id     = client.inv_selected_ext,
                local_slot = ev.src_slot,
            })
        case .Inventory_Swap_Or_Merge:
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Inventory_Action{
                action   = .Swap_Or_Merge,
                src_slot = ev.src_slot,
                dst_slot = ev.dst_slot,
                count    = ev.count,
            })
        case .Inventory_Split_Half:
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Inventory_Action{
                action   = .Split_Half,
                src_slot = ev.src_slot,
                dst_slot = ev.dst_slot,
                count    = ev.count,
            })
        case .Inventory_Drop:
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Inventory_Action{
                action   = .Drop,
                src_slot = ev.src_slot,
                dst_slot = ev.dst_slot,
                count    = ev.count,
            })
        case .Chest_Transfer:
            if client.open_chest.valid {
                net_adapter.io_box_send(&client.net, net_adapter.Cmd_Chest_Action{
                    coord       = client.open_chest.coord,
                    action      = 0,
                    chest_slot  = ev.src_slot,
                    player_slot = ev.dst_slot,
                    to_player   = ev.count > 0,
                })
            }
        case .Chest_Close:
            if client.open_chest.valid {
                net_adapter.io_box_send(&client.net, net_adapter.Cmd_Chest_Action{
                    coord  = client.open_chest.coord,
                    action = 2,
                })
                client.open_chest.valid = false
            }
        case .Artifice_Preview:
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Artifice_Synthesize{
                depth = 4, preview_only = true,
            })
        case .Artifice_Craft:
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Artifice_Synthesize{
                depth = 4, preview_only = false,
            })
        }
    }
}

orch_update_debug_overlay :: proc(client: ^Client) {
    orch_prof_scope(&client.prof, .Debug_Overlay)
    now := glfw.GetTime()
    if client.debug_last_time > 0 {
        raw_dt := max(now - client.debug_last_time, 1e-6)
        client.debug_frame_ms = raw_dt * 1000.0
        inst_fps := 1.0 / raw_dt
        client.debug_fps = inst_fps if client.debug_fps == 0 else math.lerp(client.debug_fps, inst_fps, f64(0.1))
    }
    client.debug_last_time = now

    if !client.gui.model.debug_open do return
    if client.gui.debug_left_count > 0 && now < client.debug_next_ui_time do return
    client.debug_next_ui_time = now + 0.05
    gui.gui_debug_clear(&client.gui)

    r  := &client.render_state
    gs := &client.gui

    gui.gui_debug_left(gs, fmt.tprintf("Lundragenion | Frame %d | %.0f FPS (%.2f ms)",
    client.frames, client.debug_fps, client.debug_frame_ms))

    world_pos := physics.local_to_blocks(client.player_body.origin, client.player_body.pos) if client.has_spawned else [3]f64{r.camera.position.x, r.camera.position.y, r.camera.position.z}
    cc := world_client.op_chunk_of_position(world_pos)
    lx := int(math.floor(world_pos.x)) - int(cc.x) * ck.CHUNK_EDGE
    ly := int(math.floor(world_pos.y)) - int(cc.y) * ck.CHUNK_EDGE
    lz := int(math.floor(world_pos.z)) - int(cc.z) * ck.CHUNK_EDGE

    gui.gui_debug_left(gs, fmt.tprintf("XYZ: %.3f / %.3f / %.3f", world_pos.x, world_pos.y, world_pos.z))
    gui.gui_debug_left(gs, fmt.tprintf("Chunk: %d %d %d (local: %d %d %d)", cc.x, cc.y, cc.z, lx, ly, lz))

    vel := client.player_body.vel
    speed := linalg.length(vel)
    gui.gui_debug_left(gs, fmt.tprintf("Vel: %.2f %.2f %.2f (%.2f b/s) | Flags: 0x%X",
    vel.x, vel.y, vel.z, speed, client.player_body.flags))

    fwd := engine_math.camera_forward(client.player_rot)
    gui.gui_debug_left(gs, fmt.tprintf("Facing: (%.2f, %.2f, %.2f) | Cam: %v | Mode: %v | Fly: %s",
    fwd.x, fwd.y, fwd.z, client.camera_mode, client.input.mouse.mode, "ON" if client.is_flying else "OFF"))

    gui.gui_debug_left(gs, fmt.tprintf("Render: RT=%s (F4) | AO=%s (F6) | RTAO=%s",
    "ON" if r.rt_enabled else "OFF", "ON" if r.ao_enabled else "OFF", "ON" if r.rtao_enabled else "OFF"))

    st := world_client.op_space_stats(&client.world)
    gui.gui_debug_left(gs, fmt.tprintf("Chunks: store=%d | sphere=%d (ok=%d req=%d bad=%d) | R=%d",
    st.total_store, len(client.world.space_map.sphere), st.loaded, st.requested, st.unavailable, client.world.space_map.radius))

    gui.gui_debug_left(gs, fmt.tprintf("World Y: [%d..%d] | Sea: %d | Grav: %.2f",
    client.world.solid.min_chunk_y, client.world.solid.max_chunk_y, client.world_rules.sea_level, client.phys_rules.gravity))

    gui.gui_debug_left(gs, fmt.tprintf("Net: %v (%v) %s:%d | Entity=%d Spawned=%v",
    net_adapter.io_box_phase(&client.net), net_adapter.io_box_standard(&client.net),
    client.net.host, client.net.port, client.player_entity_id, client.has_spawned))

    v := r.vulkan_version
    gui.gui_debug_right(gs, fmt.tprintf("Vulkan %d.%d.%d | %dx%d | FOV %.0f | Far %.0f",
    v.major, v.minor, v.path, r.vk.extent.width, r.vk.extent.height, r.camera.fov_y, r.camera.far))

    gui.gui_debug_right(gs, fmt.tprintf("ChunkGPU: %v", render.chunk_gpu_report(r)))

    gui.gui_debug_right(gs, fmt.tprintf("Entity draws: %d | GUI cmds: %d/%d | Font: %dx%d",
    len(r.entity_draws), len(gs.commands), render.MAX_GUI_COMMANDS, gs.font.width, gs.font.height))

    gui.gui_debug_right(gs, fmt.tprintf("GUI hit: widget=%d slot=%d held=%d selected=%d",
    gs.hovered_idx, gs.hovered_slot, gs.held_slot, gs.model.selected_slot))

    ms := &gs.model.stats
    gui.gui_debug_right(gs, fmt.tprintf("HP %.0f/%.0f | Food %.1f/%.0f | Stam %.0f | O2 %.0f | Lvl %d",
    ms.hp, ms.max_hp, ms.hunger, ms.max_hunger, ms.stamina, ms.oxygen, ms.level))

    frame_avg := max(client.prof.entries[.Frame_Total].avg_ms, 1e-6)
    gui.gui_debug_right(gs, "--- Timings (avg / last / max ms) ---")
    for sec in Prof_Section {
        e := &client.prof.entries[sec]
        pct := (e.avg_ms / frame_avg) * 100.0
        if e.last_calls > 1 {
            gui.gui_debug_right(gs, fmt.tprintf("%-14s %5.2f / %5.2f / %6.2f (%4.1f%%) x%d",
            PROF_SECTION_NAMES[sec], e.avg_ms, e.last_ms, e.max_ms, pct, e.last_calls))
        } else {
            gui.gui_debug_right(gs, fmt.tprintf("%-14s %5.2f / %5.2f / %6.2f (%4.1f%%)",
            PROF_SECTION_NAMES[sec], e.avg_ms, e.last_ms, e.max_ms, pct))
        }
    }
}

orch_register_gui_backend :: proc(client: ^Client) {
    gui.gui_set_action_context(&client.gui, client)
    gui.gui_set_render_distance(&client.gui, client.world.space_map.radius, world_client.MAX_RENDER_RADIUS)
    client.gui.model.rt_enabled     = client.render_state.rt_enabled
    client.gui.model.rt_shadows     = client.render_state.rt_shadows
    client.gui.model.rt_reflections = client.render_state.rt_reflections
    client.gui.model.rtao_enabled   = client.render_state.rtao_enabled
    client.gui.model.ao_strength    = client.render_state.ao_strength

    gui.gui_register_action(&client.gui, "quit", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        c.input.quit_requested = true
    })

    gui.gui_register_action(&client.gui, "render_dist_inc", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        orch_change_render_distance(c, +1)
    })

    gui.gui_register_action(&client.gui, "render_dist_dec", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        orch_change_render_distance(c, -1)
    })

    gui.gui_register_action(&client.gui, "toggle_rt", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        c.render_state.rt_enabled = !c.render_state.rt_enabled
        ctx.gui.model.rt_enabled = c.render_state.rt_enabled
    })

    gui.gui_register_action(&client.gui, "toggle_shadows", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        c.render_state.rt_shadows = !c.render_state.rt_shadows
        ctx.gui.model.rt_shadows = c.render_state.rt_shadows
    })

    gui.gui_register_action(&client.gui, "toggle_reflections", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        c.render_state.rt_reflections = !c.render_state.rt_reflections
        ctx.gui.model.rt_reflections = c.render_state.rt_reflections
    })

    gui.gui_register_action(&client.gui, "toggle_rtao", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        c.render_state.rtao_enabled = !c.render_state.rtao_enabled
        ctx.gui.model.rtao_enabled = c.render_state.rtao_enabled
    })

    gui.gui_register_action(&client.gui, "ao_strength_inc", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        v := clamp(c.render_state.ao_strength + 0.1, f32(0.0), f32(1.0))
        c.render_state.ao_strength = v
        c.render_state.ao_enabled = v > 0.01
        ctx.gui.model.ao_strength = v
    })

    gui.gui_register_action(&client.gui, "ao_strength_dec", proc(ctx: ^gui.Gui_Action_Context) {
        c := cast(^Client)ctx.user_data
        v := clamp(c.render_state.ao_strength - 0.1, f32(0.0), f32(1.0))
        c.render_state.ao_strength = v
        c.render_state.ao_enabled = v > 0.01
        ctx.gui.model.ao_strength = v
    })
}

orch_change_render_distance :: proc(client: ^Client, delta: i32) {
    cur := client.world.space_map.radius
    new_r := world_client.set_render_distance(&client.world, &client.render_state, cur + delta)
    gui.gui_set_render_distance(&client.gui, new_r, world_client.MAX_RENDER_RADIUS)
    if new_r != cur {
        net_adapter.io_box_send(&client.net, net_adapter.Cmd_View_Distance{radius = u16(new_r)})
    }
}

orch_sync_gui_inventory :: proc(client: ^Client) {
    tmp_exts  := make([]gui.Gui_Ext_View, len(client.inv_extensions), context.temp_allocator)
    tmp_slots := make([]gui.Slot_Data, len(client.inv_slots), context.temp_allocator)
    for e, i in client.inv_extensions {
        tmp_exts[i] = gui.Gui_Ext_View{
            id          = e.id,
            kind        = e.kind,
            flags       = e.flags,
            slot_offset = e.slot_offset,
            slot_count  = e.slot_count,
            slot_cap    = e.slot_cap,
        }
    }
    for s, i in client.inv_slots {
        tmp_slots[i] = gui.Slot_Data{s.item_id, s.count, s.durability, s.meta}
    }
    gui.gui_set_dynamic_inventory(&client.gui, client.inv_selected_ext, client.inv_selected_local, tmp_exts, tmp_slots)
}

client_net_tick :: proc(client: ^Client) {
    orch_prof_scope(&client.prof, .Net_Tick)

    {
        orch_prof_scope(&client.prof, .Net_Poll)
        for ev in net_adapter.io_box_poll_ctrl(&client.net) {
            #partial switch e in ev {
            case net_adapter.Event_Session_Ready:
                client.phys_rules  = e.physics
                client.world_rules = e.world
                if e.world.min_chunk_y != 0 || e.world.max_chunk_y != 0 {
                    client.world.solid.min_chunk_y = e.world.min_chunk_y
                    client.world.solid.max_chunk_y = e.world.max_chunk_y
                }

            case net_adapter.Event_Server_Trusted:
                orch_known_server_save(client.net.host, client.net.port, e.server_pub)
                fmt.println("[client] Публичный ключ сервера сохранён (TOFU)")

            case net_adapter.Event_Auth_Failed:
                fmt.eprintfln("[client] Ошибка входа (%v): %s", e.status, e.reason)

            case net_adapter.Event_Join_Accepted:
                client.player_entity_id = e.entity_id
                fmt.println("[client] Сервер принял подключение. Мой entity_id:", e.entity_id)

            case net_adapter.Event_Entity_Spawn:
                if e.entity_id == client.player_entity_id {
                    op_apply_spawn_blocks(client, e.pos_blocks)
                    fmt.println("[client] Успешный спавн на координатах:", e.pos_blocks)
                } else {
                    mem_remote_entity_upsert(client, e.entity_id, e.entity_type, e.pos_blocks)
                }

            case net_adapter.Event_Entity_Move:
                if e.entity_id == client.player_entity_id {
                    op_apply_move_blocks(client, e.pos_blocks)
                } else {
                    op_remote_entity_move(client, e.entity_id, e.pos_blocks)
                }

            case net_adapter.Event_Entity_Despawn:
                mem_remote_entity_remove(client, e.entity_id)

            case net_adapter.Event_Chat:
                fmt.println("[chat]", e.message)

            case net_adapter.Event_Stats_Sync:
                if e.entity_id == client.player_entity_id {
                    gui.gui_set_stats(&client.gui, gui.Stats_Data{
                        hp          = e.stats.hp,
                        max_hp      = e.stats.max_hp,
                        stamina     = e.stats.stamina,
                        max_stamina = e.stats.max_stamina,
                        hunger      = e.stats.hunger,
                        max_hunger  = e.stats.max_hunger,
                        oxygen      = e.stats.oxygen,
                        max_oxygen  = e.stats.max_oxygen,
                        level       = e.stats.level,
                        xp          = e.stats.xp,
                    })
                }

            case net_adapter.Event_Inventory_Sync:
                client.inv_selected_ext   = e.selected_ext
                client.inv_selected_local = e.selected_local
                mem_client_set_inventory(client, e.extensions, e.slots)
                orch_sync_gui_inventory(client)

            case net_adapter.Event_Inventory_Slot:
                if int(e.slot) < len(client.inv_slots) {
                    client.inv_slots[e.slot] = e.item
                }
                gui.gui_set_slot(&client.gui, int(e.slot), gui.Slot_Data{
                    item_id    = e.item.item_id,
                    count      = e.item.count,
                    durability = e.item.durability,
                    meta       = e.item.meta,
                })

            case net_adapter.Event_Item_Def_Sync:
                mem_store_item_def(client, e.def)

            case net_adapter.Event_Item_Def_Name:
                mem_store_item_name(client, e.id, e.name)
                gui.gui_set_item_name(&client.gui, e.id, e.name)

            case net_adapter.Event_Material_Def_Sync:
                mem_store_material_def(client, e)

            case net_adapter.Event_Blueprint_Def_Sync:
                mem_store_blueprint_def(client, e)

            case net_adapter.Event_Catalog_Sync_Done:
                client.catalogs_ready = true
                fmt.printfln("[client] Каталоги получены: items=%d mats=%d bps=%d",
                e.total_items, e.total_materials, e.total_blueprints)

            case net_adapter.Event_Artifice_Report:
                client.artifice_report  = e
                client.has_artifice_rep = true
                gui.gui_set_artifice_report(&client.gui, true, e.clean_probability, e.outcome)

            case net_adapter.Event_Crafted_Instance_Sync:
                client.crafted_instances[e.instance_id] = e

            case net_adapter.Event_Character_Sheet_Sync:
                if e.entity_id == client.player_entity_id {
                    client.char_sheet = e
                    gui.gui_set_sheet(&client.gui, e.armor, e.melee_power, e.dig_power,
                    e.mana_conductivity, e.unlocked_artifact_slots, e.unlocked_backpack_slots)
                }

            case net_adapter.Event_Block_Mining_Progress:
                if e.entity_id == client.player_entity_id {
                    client.mining_target   = e.coord
                    client.mining_progress = e.progress
                    client.mining_active   = e.active
                    gui.gui_set_mining(&client.gui, e.active, e.progress)
                }

            case net_adapter.Event_Block_Delta:
                world_client.apply_block_delta(&client.world, &client.render_state, e.coord, e.new_block)

            case net_adapter.Event_Block_Batch_Delta:
                for d in e.deltas {
                    world_client.apply_block_delta(&client.world, &client.render_state, d.coord, d.new_block)
                }

            case net_adapter.Event_Chest_Open:
                op_apply_chest_open(&client.open_chest, e)
                tmp_slots := make([]gui.Slot_Data, len(e.slots), context.temp_allocator)
                for s, i in e.slots {
                    tmp_slots[i] = {s.item_id, s.count, s.durability, s.meta}
                }
                gui.gui_set_chest_open(&client.gui, true, e.is_paired, tmp_slots)
                gui.gui_set_inventory_open(&client.gui, true)

            case net_adapter.Event_Chest_Slot_Update:
                if client.open_chest.valid && client.open_chest.coord == e.coord {
                    if int(e.chest_slot) < client.open_chest.slot_cnt {
                        client.open_chest.slots[e.chest_slot] = e.item
                        gui.gui_set_chest_slot(&client.gui, int(e.chest_slot), {
                            e.item.item_id, e.item.count, e.item.durability, e.item.meta,
                        })
                    }
                }

            case net_adapter.Event_Entity_Materia_Sync:
                mem_remote_entity_set_materia(client, e.entity_id, e.kind_mask, e.materia)

            case net_adapter.Event_Entity_Morphology_Sync:
                mem_remote_entity_set_soma(client, e.entity_id, e.soma)

            case net_adapter.Event_Soul_State_Sync:
                client.soul_state = e

            case net_adapter.Event_Exercise_State:
                if e.entity_id == client.player_entity_id {
                    client.exercise_kind    = e.kind
                    client.exercise_active  = e.active
                    client.exercise_fatigue = e.fatigue
                    gui.gui_set_exercise(&client.gui, e.active, e.kind, e.fatigue)
                }

            case net_adapter.Event_Training_Progress:
                if e.entity_id == client.player_entity_id {
                    client.exercise_fatigue = e.fatigue
                }

            case net_adapter.Event_Client_Frame_4D:
                client.frame_4d = e

            case net_adapter.Event_Chunk_4D_Data:
                if e.coord.w == client.frame_4d.w_sheet {
                    world_client.apply_chunk_packet(&client.world, &client.render_state, {e.coord.x, e.coord.y, e.coord.z}, e.blocks)
                }
                mem_free_net_chunk_blocks(e.blocks)

            case net_adapter.Event_Disconnected:
                fmt.println("[client] Связь с сервером потеряна")
            }
        }
    }

    chunk_budget_start := time.tick_now()
    for {
        ch, ok := net_adapter.io_box_poll_chunk(&client.net)
        if !ok do break
        {
            orch_prof_scope(&client.prof, .Net_Chunks)
            world_client.apply_chunk_packet(&client.world, &client.render_state, ch.coord, ch.blocks)
        }
        mem_free_net_chunk_blocks(ch.blocks)
        if time.duration_milliseconds(time.tick_since(chunk_budget_start)) >= CHUNK_APPLY_BUDGET_MS {
            break
        }
    }
}

orch_gui_build_task_proc :: proc(start, end, tid: u32, data: rawptr) {
    client := (^Client)(data)
    orch_prof_scope(&client.prof, .GUI)
    gui.gui_step_build_commands(&client.gui)
}

apply_input_pre_render :: proc(client: ^Client) {
    orch_prof_scope(&client.prof, .Input_Total)
    defer input.op_input_end_frame(&client.input)

    if client.camera_mode == .First_Person {
        half_w := f32(min(physics.Human_aabb.x, physics.Human_aabb.z))
        if half_w > 0.45 do half_w *= 0.5
        client.render_state.camera.near = render.op_camera_safe_near(
        half_w,
        client.render_state.camera.fov_y,
        client.render_state.window.aspect,
        )
    } else {
        client.render_state.camera.near = 0.1
    }

    orch_update_debug_overlay(client)
    {
        orch_prof_scope(&client.prof, .GUI)
        gui.gui_step_input(&client.gui, &client.render_state, &client.input)
        orch_send_gui_net_events(client)
    }

    if client.player_rot.p.w != 0 || client.player_rot.p.x != 0 || client.player_rot.p.y != 0 || client.player_rot.p.z != 0 {
        client.render_state.camera.transposition = client.player_rot
    }

    input.update_camera_rotation(&client.render_state.camera, &client.input.mouse)
    client.player_rot = client.render_state.camera.transposition
    op_handle_camera_mode_toggle(client)
    orch_handle_render_toggles(client)

    if !client.has_spawned do return

    now := glfw.GetTime()
    if client.last_frame_time == 0 do client.last_frame_time = now
    dt := min(now - client.last_frame_time, 0.1)
    client.last_frame_time = now

    forward := engine_math.camera_forward(client.player_rot)
    right   := engine_math.camera_right(client.player_rot)

    wish: [3]f64
    jump, descend, sprint: bool
    if !client.input.mouse.cursor_unlocked {
        wish, jump, descend, sprint, _ = op_collect_wish_dir(&client.input, forward, right)
    }
    orch_handle_flight_toggle(client, jump, now)
    stepped := orch_step_player_physics(client, wish, jump, descend, sprint, dt)

    world_pos := physics.local_to_blocks(client.player_body.origin, client.player_body.pos)
    eye_h     := client.phys_rules.eye_height if client.phys_rules.eye_height > 0 else EYE_HEIGHT

    {
        orch_prof_scope(&client.prof, .Entity_And_Cam)
        cam_pos, render_rot := op_compute_camera_pose(world_pos, eye_h, client.player_rot, forward, client.camera_mode)

        client.render_state.camera.position      = {cam_pos.x, cam_pos.y, cam_pos.z, 0}
        client.render_state.camera.transposition = render_rot

        orch_queue_player_entity_draw(client, world_pos, cam_pos, forward)

        if stepped && world_pos != client.last_sent_pos {
            client.last_sent_pos = world_pos
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Player_Move{
                entity_id  = client.player_entity_id,
                pos_blocks = world_pos,
            })
        }
    }

    // --- Взаимодействие с блоками (копание / строительство / двери / сундуки) и упражнения ---
    if !client.input.mouse.cursor_unlocked {
        eye_pos := [3]f64{world_pos.x, world_pos.y + eye_h, world_pos.z}
        dir     := [3]f64{f64(forward.x), f64(forward.y), f64(forward.z)}
        hit, hit_coord, hit_face := world_client.raycast_solid_block(&client.world, eye_pos, dir, 5.5)

        if hit {
            scale := gui.op_effective_scale(&client.gui)
            vw, vh := gui.op_calc_virtual_screen(f32(client.render_state.vk.extent.width), f32(client.render_state.vk.extent.height), scale)
            if frect, fok := op_project_block_face(client.render_state.camera, client.render_state.window.aspect, vw, vh, hit_coord, hit_face); fok {
                gui.gui_set_target_rect(&client.gui, true, frect)
            } else {
                gui.gui_set_target_rect(&client.gui, false)
            }
        } else {
            gui.gui_set_target_rect(&client.gui, false)
        }

        if hit && client.input.mouse.left_down {
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Block_Action{
                action     = 0, // Mine_Tick
                coord      = hit_coord,
                face       = hit_face,
                yaw_facing = op_yaw_to_facing4(forward),
                dt         = clamp(f32(dt), 0.001, 0.25),
            })
        } else if (!hit || !client.input.mouse.left_down) && client.mining_active {
            client.mining_active   = false
            client.mining_progress = 0
            gui.gui_set_mining(&client.gui, false, 0)
        }

        if hit && client.input.mouse.right_pressed {
            held_place     := op_held_place_block(client)
            is_interactive := op_is_interactive_block_at(&client.world, &client.blocks_state, hit_coord)
            act: u8 = 2 if (sprint || is_interactive || held_place == 0) else 1
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Block_Action{
                action     = act,
                coord      = hit_coord,
                face       = hit_face,
                yaw_facing = op_yaw_to_facing4(forward),
                dt         = 0,
            })
        }

        g_down := input.op_input_key_down(&client.input, glfw.KEY_G)
        if g_down && !client.exercise_key_prev {
            net_adapter.io_box_send(&client.net, net_adapter.Cmd_Exercise_Command{
                kind  = 5 if sprint else 1, // Aether_Breathing / Push_Ups
                start = !client.exercise_active,
            })
        }
        client.exercise_key_prev = g_down
    } else if client.mining_active {
        client.mining_active   = false
        client.mining_progress = 0
        gui.gui_set_mining(&client.gui, false, 0)
    }
}

setup_player_model :: proc(client: ^Client) {
    player_verts, ok := render.load_obj_model("resources/models/player.obj", [3]f32{0.8, 0.8, 0.8})
    if !ok do return
    defer mem_free_player_verts(player_verts)

    min_v, max_v, size, scaled, scale := op_scale_player_model(player_verts[:])
    fmt.printfln("[Model Bounds] min: %v, max: %v, размер: %v", min_v, max_v, size)
    if scaled {
        fmt.printfln("[Model] Модель слишком большая! Авто-масштабирование на %f", scale)
    }

    render.upload_vertices(&client.render_state, player_verts[:])
    client.player_model_verts = u32(len(player_verts))
    fmt.printfln("[Model] Модель загружена: %d вершин", client.player_model_verts)
}

resolve_connect_target_temp :: proc() -> (host: string, port: int, nickname: string) {
    host = SERVER_HOST
    port = SERVER_PORT
    nickname = "player"

    cfg_path := ""
    if os.exists("server.txt") {
        cfg_path = "server.txt"
    } else if os.exists("resources/server.txt") {
        cfg_path = "resources/server.txt"
    }
    if cfg_path != "" {
        if data, err := os.read_entire_file(cfg_path, context.temp_allocator); err == nil {
            for line in strings.split_lines(string(data), context.temp_allocator) {
                t := strings.trim_space(line)
                if len(t) == 0 || strings.has_prefix(t, "#") do continue
                parts := strings.fields(t, context.temp_allocator)
                if len(parts) >= 1 {
                    if colon := strings.index_byte(parts[0], ':'); colon > 0 {
                        host = parts[0][:colon]
                        if p, ok := strconv.parse_int(parts[0][colon + 1:]); ok do port = p
                    } else {
                        host = parts[0]
                    }
                }
                if len(parts) >= 2 {
                    if p, ok := strconv.parse_int(parts[1]); ok {
                        port = p
                        if len(parts) >= 3 do nickname = parts[2]
                    } else {
                        nickname = parts[1]
                    }
                }
                break
            }
        }
    }

    if len(os.args) >= 2 {
        arg1 := os.args[1]
        if colon := strings.index_byte(arg1, ':'); colon > 0 {
            host = arg1[:colon]
            if p, ok := strconv.parse_int(arg1[colon + 1:]); ok do port = p
        } else {
            host = arg1
        }
    }
    if len(os.args) >= 3 {
        if p, ok := strconv.parse_int(os.args[2]); ok {
            port = p
            if len(os.args) >= 4 do nickname = os.args[3]
        } else {
            nickname = os.args[2]
        }
    }
    return
}

// ============================================================================
// [Orchestration :: Spine (Init -> Run -> Pre_Exit -> Exit)]
// ============================================================================

client_init :: proc(client: ^Client) -> My_Error {
// 1. Ветка регистров блоков
    t0 := time.tick_now()
    if !registers.blocks_init(&client.blocks_state, client.blocks_cfg) {
        return .BlocksInitializationFail
    }
    client.flags.blocks_initialized = true
    blocks_defs_path := "resources/blocks" if os.exists("resources/blocks") else "resources/blocks.json"
    if !registers.blocks_load_and_bake(&client.blocks_state, blocks_defs_path) {
        return .BlocksInitializationFail
    }
    client.prof.startup_ms[.Blocks_Setup] = time.duration_milliseconds(time.tick_since(t0))

    // 2. Хранилище мира и GUI
    t0 = time.tick_now()
    mem_client_init_storage(client)
    world_client.set_blocks_view(&client.world, registers.blocks_read_view(&client.blocks_state))
    orch_register_gui_backend(client)
    client.prof.startup_ms[.Storage_And_GUI] = time.duration_milliseconds(time.tick_since(t0))

    // 3. Рендер и ввод
    t0 = time.tick_now()
    if !render.init_render(&client.render_state, registers.blocks_names_view(&client.blocks_state)) {
        fmt.println("Initialization failed")
        return .RenderInitializationFail
    }
    client.flags.render_initialized = true
    mem_client_reserve_draw_queues(client)
    client.prof.startup_ms[.Render_Init] = time.duration_milliseconds(time.tick_since(t0))

    client.player_rot = engine_math.rot4d_identity()
    glfw.SwapInterval(1)
    input.input_init(glfw.WindowHandle(client.render_state.window.handle), &client.input)

    // 4. Модель игрока
    t0 = time.tick_now()
    setup_player_model(client)
    client.prof.startup_ms[.Player_Model] = time.duration_milliseconds(time.tick_since(t0))

    // 5. Сеть (передаём read-only lookup из Contracts и декодер чанков из Spine)
    srv_host, srv_port, srv_nick := resolve_connect_target_temp()
    fmt.printfln("[client] Подключение к %s:%d (ник: %s)...", srv_host, srv_port, srv_nick)
    t0 = time.tick_now()
    block_lookup := registers.blocks_lookup_view(&client.blocks_state)
    chunk_hooks := net_adapter.Chunk_Codec_Hooks{
        max_encoded_bytes = ck.CODEC_MAX_ENCODED,
        decode_blocks     = proc(src: []u8, dst: []u16) -> bool {
            return ck.chunk_decode_blocks(src, dst)
        },
    }
    net_ok := net_adapter.io_box_connect(
    &client.net,
    srv_host,
    srv_port,
    srv_nick,
    block_lookup = block_lookup,
    chunk_codec  = chunk_hooks,
    )
    mem_client_reset_temp()
    if !net_ok {
        fmt.println("Network initialization failed")
        return .NetworkInitializationFail
    }
    client.flags.net_initialized = true
    client.prof.startup_ms[.Net_Connect] = time.duration_milliseconds(time.tick_since(t0))
    orch_prof_print_startup(&client.prof)

    // 6. Планировщик задач
    if !aspid_core.core_init(&client.sched_core, CLIENT_WORKER_THREADS) {
        fmt.println("Client scheduler initialization failed")
        return .RenderInitializationFail
    }
    aspid_tasks.task_scheduler_bind(&client.ts_sched, &client.sched_core)
    world_client.bind_scheduler(&client.world, &client.ts_sched)
    client.flags.sched_initialized = true

    client.render_state.hooks.user_data = &client.world
    client.render_state.hooks.prepare_cull = proc(r: ^render.State, frame: u32, user_data: rawptr) {
        wc := (^world_client.World_Client)(user_data)
        world_client.update_cave_culling(wc, r, frame)
    }

    return .None
}

client_run :: proc(client: ^Client) -> (render_error: bool, elapsed: f64) {
    gui_task: aspid_tasks.Task_Set
    client.flags.loop_live = true
    start_time := glfw.GetTime()

    for client.flags.loop_live && !glfw.WindowShouldClose(glfw.WindowHandle(client.render_state.window.handle)) {
        frame_start := time.tick_now()
        defer {
            op_prof_record(&client.prof, .Frame_Total, time.tick_since(frame_start))
            op_prof_end_frame(&client.prof)
        }
        defer mem_client_reset_temp()

        if client.input.quit_requested {
            client.flags.loop_live = false
            break
        }

        // 1. Сеть и запросы чанков
        client_net_tick(client)
        if client.has_spawned {
            orch_prof_scope(&client.prof, .Chunk_Request)
            world_client.chunk_request(&client.world, &client.render_state, &client.net, glfw.GetTime())
        }

        // 2. Параллельный мешинг + ввод/физика на Thread 0
        world_client.kick_mesh_batch(&client.world)
        apply_input_pre_render(client)
        world_client.finish_mesh_batch(&client.world, &client.render_state)

        // 3. Параллельная сборка GUI и рендер
        aspid_tasks.task_set_init(&gui_task, 1, orch_gui_build_task_proc, client)
        aspid_tasks.sched_add_task_set(&client.ts_sched, &gui_task)

        {
            orch_prof_scope(&client.prof, .Render)
            if !render.render_frame(&client.render_state) {
                fmt.println("Render failed")
                render_error = true
                aspid_tasks.sched_wait_for_task(&client.ts_sched, &gui_task.base)
                break
            }
        }

        // 4. Синхронизация и загрузка GUI до сброса temp_allocator
        aspid_tasks.sched_wait_for_task(&client.ts_sched, &gui_task.base)
        {
            orch_prof_scope(&client.prof, .GUI)
            gui.gui_step_upload(&client.gui, &client.render_state)
        }

        client.frames += 1
    }

    elapsed = glfw.GetTime() - start_time
    return
}

client_pre_exit :: proc(client: ^Client, elapsed: f64) {
    if client.flags.blocks_initialized {
        _ = registers.blocks_pre_exit(&client.blocks_state, client.blocks_cfg)
    }
    if elapsed > 0 {
        fmt.println("avg fps:")
        fmt.println(f64(client.frames) / elapsed)
    }
    orch_prof_print_summary(&client.prof)
}

main :: proc() {
    if !os.exists("resources/blocks") && !os.exists("resources/blocks.json") &&
    (os.exists("../resources/blocks") || os.exists("../resources/blocks.json")) {
        _ = os.change_directory("..")
    }

    client: Client

    if init_err := client_init(&client); init_err != .None {
        mem_client_exit(&client)
        os.exit(int(init_err))
    }

    render_error, elapsed := client_run(&client)
    client_pre_exit(&client, elapsed)

    mem_client_exit(&client)
    if render_error do os.exit(int(My_Error.RenderFail))
    os.exit(int(My_Error.None))
}