package net_adapter

import "core:encoding/json"
import "core:fmt"
import "core:sync"
import "core:time"

import ct "../contracts"
import "../../network"
import "../../server_io"

// ============================================================================
// [Orchestration :: Правила и события чанков]
// ============================================================================

orch_rules_load :: proc(rules: ^Conversion_Rules, rules_dir: string, std: Standard_Kind, block_lookup: ct.Block_Lookup_View) {
    mem_rules_init_defaults(rules, op_default_rules(std))

    filename := op_standard_filename(std)
    if len(filename) == 0 do return

    path_buf: [512]u8
    path, path_ok := op_format_rule_path_into(path_buf[:], rules_dir, filename)
    if !path_ok do return

    data, exists, read_ok := res_file_read(path)
    if !exists {
        fmt.println("[net_adapter] файл правил не найден, используются встроенные правила:", path)
        return
    }
    if !read_ok {
        fmt.eprintln("[net_adapter] не удалось прочитать правила:", path)
        return
    }
    defer res_file_free(data)

    root, j_ok := res_json_parse(data)
    if !j_ok {
        fmt.eprintln("[net_adapter] ошибка JSON в файле правил:", path)
        return
    }
    defer res_json_free(&root)

    top, is_obj := root.(json.Object)
    if !is_obj do return

    op_apply_json_rules(rules, top)

    if remap_obj, has_remap := top["block_remap"].(json.Object); has_remap {
        for ext_key, val in remap_obj {
            ext_id, id_ok := op_parse_uint_ascii(ext_key)
            if !id_ok do continue
            name_str, is_str := val.(json.String)
            if !is_str do continue
            if blk_id, found := op_lookup_block_id(block_lookup, string(name_str)); found {
                mem_rules_set_remap(rules, ext_id, blk_id)
            }
        }
    }
    fmt.printfln("[net_adapter] загружены правила преобразования из %s (remap: %d)", path, len(rules.block_remap))
}

orch_push_chunk_event :: proc(a: ^Adapter, coord: [3]i32, raw_blocks: []u16) {
    if a.rules.chunk.edge != ct.CHUNK_EDGE || len(raw_blocks) != ct.CHUNK_BLOCK_COUNT do return

    if a.rules.chunk.layout == .Morton_4x4x4 && len(a.rules.block_remap) == 0 {
        mem_push_chunk_event_copy(a, coord, raw_blocks)
    } else {
        op_convert_chunk_to_morton(&a.rules, raw_blocks, a.chunk_scratch)
        mem_push_chunk_event_copy(a, coord, a.chunk_scratch)
    }
}

// ============================================================================
// [Orchestration :: Драйвер Lundragenion V1]
// ============================================================================

@(private = "file")
drv_l1_pack_and_queue :: proc(
a: ^Adapter,
pkt_name: string,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^server_io.Codec_Context) -> bool,
) {
    pid, ok := server_io.op_packet_lookup(&a.drv_l1.reg, pkt_name)
    if !ok do return
    wire, ch, packed := server_io.packet_pack(&a.drv_l1.reg, &a.drv_l1.tx_scratch, pid, pkt, encode_fn)
    if !packed do return
    network.outbox_to_server(&a.drv_l1.outbox, ch, wire)
}

drv_l1_start :: proc(a: ^Adapter) -> bool {
    if !server_io.net_registry_init(&a.drv_l1.reg, a.chunk_codec) {
        res_l1_stop(a)
        return false
    }
    mem_l1_alloc_scratch(a)

    ch_buf: [server_io.MAX_CHANNELS]network.Channel_Config

    ch_count := op_build_network_channels(a.drv_l1.reg.ch_specs[:], a.drv_l1.channels_cfg[:])

    if !res_l1_connect(a, a.drv_l1.channels_cfg[:ch_count]) {
        res_l1_stop(a)
        return false
    }

    drv_l1_pack_and_queue(a, "base:join", server_io.Packet_Join{
        protocol_version = server_io.PROTOCOL_VERSION,
        nickname         = a.nickname if len(a.nickname) > 0 else "player",
    }, server_io.encode_Packet_Join)
    network.outbox_flush_client(&a.drv_l1.outbox, &a.drv_l1.conn)
    return true
}

drv_l1_poll :: proc(a: ^Adapter) {
    if !a.drv_l1.active do return

    network.inbox_pull_client(&a.drv_l1.inbox, &a.drv_l1.conn)
    defer network.inbox_clear(&a.drv_l1.inbox)

    for &ev in a.drv_l1.inbox.events {
        #partial switch ev.type {
        case .Data_Received:
            pid, body, ok := server_io.op_read_packet_id(ev.payload)
            if !ok || !server_io.op_packet_allowed(&a.drv_l1.reg, pid, .From_Server) do continue

            if a.phase == .Detecting {
                on_standard_recognized(a, .Lundragenion_V1)
            }
            drv_l1_translate_packet(a, pid, body)

        case .Client_Disconnected:
            if a.phase == .Connected {
                mem_push_event(a, Event_Disconnected{})
            }
        }
    }
}

@(private = "file")
drv_l1_translate_packet :: proc(a: ^Adapter, pid: server_io.Packet_Id, body: []byte) {
    if int(pid) >= len(a.drv_l1.reg.pkt_names) do return
    ctx := &a.drv_l1.reg.codec_ctx

    switch a.drv_l1.reg.pkt_names[pid] {
    case "base:join_accept":
        p, ok := server_io.decode_Packet_Join_Accept(body, ctx)
        if !ok do return
        a.rules.world = World_Rules{
            min_chunk_y = p.min_chunk_y,
            max_chunk_y = p.max_chunk_y,
            sea_level   = p.sea_level,
        }
        a.rules.physics = Physics_Rules{
            gravity         = p.gravity,
            terminal_vel    = p.terminal_vel,
            ground_friction = p.ground_friction,
            air_control     = p.air_control,
            air_horiz_drag  = p.air_horiz_drag,
            jump_speed      = p.jump_speed,
            walk_speed      = p.walk_speed,
            run_speed       = p.run_speed,
            eye_height      = p.eye_height,
        }
        mem_push_event(a, Event_Session_Ready{
            standard = a.standard,
            world    = a.rules.world,
            physics  = a.rules.physics,
        })
        mem_push_event(a, Event_Join_Accepted{entity_id = p.entity_id})

    case "base:spawn":
        p, ok := server_io.decode_Packet_Spawn(body, ctx)
        if !ok do return
        mem_push_event(a, Event_Entity_Spawn{
            entity_id   = p.entity_id,
            entity_type = p.entity_type,
            pos_blocks  = op_quants_to_blocks(p.pos),
        })

    case "base:move":
        p, ok := server_io.decode_Packet_Move(body, ctx)
        if !ok do return
        mem_push_event(a, Event_Entity_Move{
            entity_id  = p.entity_id,
            pos_blocks = op_quants_to_blocks(p.pos),
        })

    case "base:stats_sync":
        p, ok := server_io.decode_Packet_Stats_Sync(body, ctx)
        if !ok do return
        mem_push_event(a, Event_Stats_Sync{
            entity_id = p.entity_id,
            stats = Stats_Snapshot{
                hp          = p.stats.hp,
                max_hp      = p.stats.max_hp,
                stamina     = p.stats.stamina,
                max_stamina = p.stats.max_stamina,
                hunger      = p.stats.hunger,
                max_hunger  = p.stats.max_hunger,
                oxygen      = p.stats.oxygen,
                max_oxygen  = p.stats.max_oxygen,
                level       = p.stats.level,
                xp          = p.stats.xp,
            },
        })

    case "base:inventory_sync":
        p, ok := server_io.decode_Packet_Inventory_Sync(body, ctx)
        if !ok do return
        ev := Event_Inventory_Sync{selected_slot = p.selected_slot}
        for s, i in p.slots {
            ev.slots[i] = Item_Slot_Data{
                item_id    = s.item_id,
                count      = s.count,
                durability = s.durability,
                meta       = s.meta,
            }
        }
        mem_push_event(a, ev)

    case "base:inventory_slot":
        p, ok := server_io.decode_Packet_Inventory_Slot_Update(body, ctx)
        if !ok do return
        mem_push_event(a, Event_Inventory_Slot{
            slot = p.slot,
            item = Item_Slot_Data{
                item_id    = p.item.item_id,
                count      = p.item.count,
                durability = p.item.durability,
                meta       = p.item.meta,
            },
        })

    case "base:chunk":
        p, ok := server_io.decode_Packet_Chunk(body, ctx)
        if !ok {
            fmt.eprintfln("[net_adapter] Ошибка декодирования Packet_Chunk (bytes=%d)", len(body))
            return
        }
        defer server_io.destroy_Packet_Chunk(&p)
        orch_push_chunk_event(a, p.coord, p.blocks)

    case "base:chat":
        p, ok := server_io.decode_Packet_Chat(body, ctx)
        if !ok do return
        defer server_io.destroy_Packet_Chat(&p)
        mem_push_chat_event(a, p.message)
    case "base:join_reject":
        p, ok := server_io.decode_Packet_Join_Reject(body, ctx)
        if !ok do return
        defer server_io.destroy_Packet_Join_Reject(&p)
        fmt.eprintfln("[net_adapter] Сервер отклонил подключение: %s", p.reason)
        mem_push_event(a, Event_Disconnected{})
    }
}

drv_l1_flush :: proc(a: ^Adapter) {
    if !a.drv_l1.active || a.phase != .Connected do return

    for &cmd in a.out_cmds {
        switch c in cmd {
        case Cmd_Player_Move:
            drv_l1_pack_and_queue(a, "base:move", server_io.Packet_Move{
                entity_id = c.entity_id,
                pos       = op_blocks_to_quants(c.pos_blocks),
            }, server_io.encode_Packet_Move)

        case Cmd_Request_Chunk:
            drv_l1_pack_and_queue(a, "base:chunk_request", server_io.Packet_Need_Chunk{
                x = c.coord.x, y = c.coord.y, z = c.coord.z,
            }, server_io.encode_Packet_Need_Chunk)

        case Cmd_Chat:
            drv_l1_pack_and_queue(a, "base:chat", server_io.Packet_Chat{
                message = c.message,
            }, server_io.encode_Packet_Chat)

        case Cmd_Select_Slot:
            drv_l1_pack_and_queue(a, "base:select_slot", server_io.Packet_Select_Slot{
                slot = c.slot,
            }, server_io.encode_Packet_Select_Slot)

        case Cmd_Inventory_Action:
            drv_l1_pack_and_queue(a, "base:inventory_action", server_io.Packet_Inventory_Action{
                action   = server_io.Inventory_Action(c.action),
                src_slot = c.src_slot,
                dst_slot = c.dst_slot,
                count    = c.count,
            }, server_io.encode_Packet_Inventory_Action)

        case Cmd_View_Distance:
            drv_l1_pack_and_queue(a, "base:view_radius", server_io.Packet_Distance_Of_Max_Visibility_Update{
                new_radius = c.radius,
            }, server_io.encode_Packet_Distance_Of_Max_Visibility_Update)
        }
    }

    network.outbox_flush_client(&a.drv_l1.outbox, &a.drv_l1.conn)
    if a.drv_l1.outbox.failed > 0 {
        fmt.eprintln("[net_adapter] failed sends:", a.drv_l1.outbox.failed)
    }
}

// ============================================================================
// [Orchestration :: Драйвер Minecraft (каркас)]
// ============================================================================

drv_mc_probe_and_start :: proc(a: ^Adapter) -> bool {
    return res_mc_dial_tcp(a)
}

drv_mc_poll :: proc(a: ^Adapter) {
// Декодирование VarInt-пакетов Minecraft -> orch_push_chunk_event / mem_push_event
}

drv_mc_flush :: proc(a: ^Adapter) {
// Кодирование Cmd_* в пакеты Minecraft
}

// ============================================================================
// [Orchestration :: Синхронный API Adapter]
// ============================================================================

connect :: proc(
a: ^Adapter,
host: string,
port: int,
nickname: string = "player",
hint: Standard_Hint = .Auto,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: server_io.Chunk_Codec_Hooks = {},
) -> bool {
    mem_adapter_init(a, host, nickname, rules_dir, block_lookup, chunk_codec)
    a.port              = port
    a.hint              = hint
    a.detect_started_ms = res_now_ms()

    switch hint {
    case .Auto, .Lundragenion_V1:
        if !drv_l1_start(a) {
            if hint == .Lundragenion_V1 {
                disconnect(a)
                return false
            }
            if !drv_mc_probe_and_start(a) {
                disconnect(a)
                return false
            }
            on_standard_recognized(a, .Minecraft)
            return true
        }
        a.phase = .Detecting
        if hint == .Lundragenion_V1 {
            on_standard_recognized(a, .Lundragenion_V1)
        }
        return true

    case .Minecraft:
        if !drv_mc_probe_and_start(a) {
            disconnect(a)
            return false
        }
        on_standard_recognized(a, .Minecraft)
        return true
    }
    return false
}

on_standard_recognized :: proc(a: ^Adapter, std: Standard_Kind) {
    a.standard = std
    a.phase    = .Connected
    orch_rules_load(&a.rules, a.rules_dir, std, a.block_lookup)
    fmt.printfln("[net_adapter] стандарт распознан: %v", std)

    mem_push_event(a, Event_Session_Ready{
        standard = std,
        world    = a.rules.world,
        physics  = a.rules.physics,
    })
}

poll :: proc(a: ^Adapter) -> []Client_Event {
    mem_events_clear(a)
    poll_step(a)
    return a.events[:]
}

poll_step :: proc(a: ^Adapter) {
    if a.phase == .Detecting && a.hint == .Auto {
        if res_now_ms() - a.detect_started_ms >= DETECT_PROBE_TIMEOUT_MS && a.drv_l1.active {
            res_l1_stop(a)
            if drv_mc_probe_and_start(a) {
                on_standard_recognized(a, .Minecraft)
            } else {
                mem_push_event(a, Event_Disconnected{})
                a.phase = .Disconnected
                return
            }
        }
    }

    if a.drv_l1.active do drv_l1_poll(a)
    if a.drv_mc.active do drv_mc_poll(a)
}

send :: proc(a: ^Adapter, cmd: Client_Cmd) {
    if a.phase != .Connected do return
    mem_queue_cmd(a, cmd)
}

flush :: proc(a: ^Adapter) {
    if a.phase == .Connected {
        if a.drv_l1.active do drv_l1_flush(a)
        if a.drv_mc.active do drv_mc_flush(a)
    }
    mem_cmds_clear(a)
}

// ============================================================================
// [Orchestration :: Асинхронный API IO_Box]
// ============================================================================

io_box_connect :: proc(
box: ^IO_Box,
host: string,
port: int,
nickname: string = "player",
hint: Standard_Hint = .Auto,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: server_io.Chunk_Codec_Hooks = {},
) -> bool {
    box^ = {}
    if !connect(&box.adapter, host, port, nickname, hint, rules_dir, block_lookup, chunk_codec) {
        return false
    }
    if !mem_io_box_alloc_rings(box, host) {
        disconnect(&box.adapter)
        box^ = {}
        return false
    }

    box.port = port
    sync.atomic_store_explicit(&box.atomic_phase, u32(box.adapter.phase), .Release)
    sync.atomic_store_explicit(&box.atomic_standard, u32(box.adapter.standard), .Release)
    sync.atomic_store_explicit(&box.stop_flag, 0, .Relaxed)

    io_box_drain_adapter_events(box)

    if !res_io_box_start_worker(box, io_box_thread_entry) {
        io_box_disconnect(box)
        return false
    }
    return true
}

io_box_poll_ctrl :: proc(box: ^IO_Box) -> []Client_Event {
    mem_io_box_clear_ctrl_batch(box)

    for {
        ev, ok := op_spsc_pop(&box.rx_ctrl)
        if !ok do break
        mem_io_box_push_ctrl_batch(box, ev)
    }
    return box.ctrl_batch[:]
}

io_box_send :: proc(box: ^IO_Box, cmd: Client_Cmd) -> bool {
    if io_box_phase(box) != .Connected {
        return false
    }
    out_cmd := mem_clone_cmd(cmd)
    if !op_spsc_push(&box.tx_cmds, out_cmd) {
        mem_free_cmd(&out_cmd)
        return false
    }
    return true
}

@(private = "file")
io_box_drain_adapter_events :: proc(box: ^IO_Box) -> (moved_any: bool) {
    a := &box.adapter
    for box.pending_idx < len(a.events) {
        ev := a.events[box.pending_idx]
        if ch, is_chunk := ev.(Event_Chunk_Data); is_chunk {
            if !op_spsc_push(&box.rx_chunks, ch) {
                break
            }
        } else {
            if !op_spsc_push(&box.rx_ctrl, ev) {
                break
            }
        }
        box.pending_idx += 1
        moved_any = true
    }
    if box.pending_idx == len(a.events) && len(a.events) > 0 {
        mem_io_box_clear_adapter_events_keep_owned(a)
        box.pending_idx = 0
    }
    return
}

@(private = "file")
io_box_thread_entry :: proc(box: ^IO_Box) {
    a := &box.adapter

    for sync.atomic_load_explicit(&box.stop_flag, .Acquire) == 0 {
        did_work := false

        if box.pending_idx == len(a.events) {
            poll_step(a)
            sync.atomic_store_explicit(&box.atomic_phase, u32(a.phase), .Release)
            sync.atomic_store_explicit(&box.atomic_standard, u32(a.standard), .Release)
        }
        if io_box_drain_adapter_events(box) {
            did_work = true
        }

        for {
            cmd, ok := op_spsc_pop(&box.tx_cmds)
            if !ok do break
            did_work = true
            if a.phase == .Connected {
                mem_append_out_cmd(a, cmd)
            } else {
                mem_free_cmd(&cmd)
            }
        }

        if a.phase == .Connected {
            flush(a)
        } else {
            mem_cmds_clear(a)
        }

        if !did_work {
            time.sleep(500 * time.Microsecond)
        }
        mem_temp_reset()
    }
}