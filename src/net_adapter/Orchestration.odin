package net_adapter

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:sync"
import "core:time"

import ct "../contracts"
import "../../auth"
import "../../network"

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
    if !j_ok do return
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
// [Orchestration :: Общий транспорт + крипто-сессия]
// ============================================================================

@(private = "file")
adapter_queue_wire :: proc(a: ^Adapter, channel: u8, raw_wire: []byte) {
    if a == nil || !a.drv.active do return
    payload := raw_wire
    if a.auth_sess.active {
        mem_ensure_crypto_scratch(a, len(raw_wire) + auth.AUTH_AEAD_OVERHEAD)
        sealed, ok := auth.session_seal(&a.auth_sess, channel, raw_wire, a.drv.crypto_scratch[:])
        if !ok do return
        payload = sealed
    }
    network.outbox_to_server(&a.drv.outbox, channel, payload)
}

@(private = "file")
adapter_flush_transport :: proc(a: ^Adapter) {
    if a == nil || !a.drv.active do return
    switch a.drv.kind {
    case .UDP: network.outbox_flush_client(&a.drv.outbox, &a.drv.udp_conn)
    case .TCP: network.outbox_flush_tcp_client(&a.drv.outbox, &a.drv.tcp_conn)
    }
}

@(private = "file")
adapter_send_auth_hello :: proc(a: ^Adapter) {
    acfg := a.drv.auth_cfg
    hello: auth.Msg_Client_Hello
    hello, a.auth_hs = auth.client_begin_hello(acfg.protocol_version, acfg.protocol_hash)

    buf: [2 + size_of(auth.Msg_Client_Hello)]u8
    op_write_u16_le(buf[:2], acfg.id_auth_hello)
    mem.copy(&buf[2], &hello, size_of(auth.Msg_Client_Hello))
    network.outbox_to_server(&a.drv.outbox, acfg.auth_channel, buf[:])
    adapter_flush_transport(a)
}

@(private = "file")
adapter_handle_auth_packet :: proc(a: ^Adapter, payload: []byte) -> bool {
    acfg := a.drv.auth_cfg
    pid, ok := op_read_u16_le(payload)
    if !ok do return false
    body := payload[2:]

    if pid == acfg.id_auth_challenge {
        if len(body) != size_of(auth.Msg_Server_Challenge) do return false
        challenge: auth.Msg_Server_Challenge
        mem.copy(&challenge, raw_data(body), size_of(auth.Msg_Server_Challenge))

        exp_ptr := &a.expected_srv_pub if a.has_expected_srv_pub else nil
        sealed_auth, sess, srv_pub, status := auth.client_process_challenge(
        &a.auth_hs, challenge, a.nickname, a.password, exp_ptr,
        )
        // Сразу стираем пароль из RAM независимо от исхода
        mem_clear_password(a)

        if status != .Ok {
            fmt.eprintfln("[net_adapter] Ошибка аутентификации: %v", status)
            mem_push_auth_failed(a, status, "Не пройдена проверка подлинности сервера или ключа")
            mem_push_event(a, Event_Disconnected{})
            a.phase = .Disconnected
            res_transport_stop(a) // <-- останавливаем UDP и keepalive!
            return true
        }

        a.auth_sess = sess
        if !a.has_expected_srv_pub {
            mem_push_event(a, Event_Server_Trusted{server_pub = srv_pub})
        }

        // Отправляем зашифрованный Auth_Join (до установки флага отправки через a.auth_sess, т.к. у sealed_auth свой IV=0)
        join_buf: [2 + auth.MSG_CLIENT_AUTH_WIRE_SIZE]u8
        op_write_u16_le(join_buf[:2], acfg.id_auth_join)
        copy(join_buf[2:], sealed_auth[:])
        network.outbox_to_server(&a.drv.outbox, acfg.auth_channel, join_buf[:])
        adapter_flush_transport(a)

        if a.phase == .Detecting {
            on_standard_recognized(a, a.translator.standard)
        }
        return true
    }

    if pid == acfg.id_join_reject {
        mem_clear_password(a)
        if acfg.decode_join_reject != nil {
            if reason, r_ok := acfg.decode_join_reject(body); r_ok {
                fmt.eprintfln("[net_adapter] Сервер отклонил вход: %s", reason)
                delete(reason)
            }
        }
        mem_push_event(a, Event_Disconnected{})
        a.phase = .Disconnected
        res_transport_stop(a) // <-- останавливаем UDP и keepalive!
        return true
    }
    return false
}

@(private = "file")
start_with_translator :: proc(a: ^Adapter, tr: Protocol_Translator) -> bool {
    a.translator     = tr
    a.has_translator = true

    ch_count, auth_cfg, ok := tr.init_proto(tr.user_ctx, a.chunk_codec, a.drv.channels_cfg[:])
    if !ok {
        res_transport_stop(a)
        return false
    }
    a.drv.auth_cfg = auth_cfg

    if !res_transport_open(a, tr.transport, a.drv.channels_cfg[:ch_count]) {
        res_transport_stop(a)
        return false
    }

    if auth_cfg.enabled {
        adapter_send_auth_hello(a)
    } else if tr.on_connected != nil {
        tx := Translator_Send_Ctx{adapter = a, rules = &a.rules, send_wire = adapter_queue_wire}
        tr.on_connected(tr.user_ctx, a.nickname, tx)
        adapter_flush_transport(a)
    }
    return true
}

@(private = "file")
resolve_builtin_translator :: proc(hint: Standard_Hint) -> (Protocol_Translator, bool) {
    switch hint {
    case .Auto, .Lundragenion_V1: return translator_lundragenion(), true
    case .Minecraft:              return translator_minecraft(), true
    }
    return {}, false
}

// ============================================================================
// [Orchestration :: Синхронный API Adapter]
// ============================================================================

connect_with_translator :: proc(
a: ^Adapter,
translator: Protocol_Translator,
host: string,
port: int,
nickname: string = "player",
password: string = "",
expected_srv_pub: ^[32]u8 = nil,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: Chunk_Codec_Hooks = {},
) -> bool {
    mem_adapter_init(a, host, nickname, password, rules_dir, expected_srv_pub, block_lookup, chunk_codec)
    a.port              = port
    a.hint              = .Auto
    a.detect_started_ms = res_now_ms()

    if !start_with_translator(a, translator) {
        disconnect(a)
        return false
    }
    a.phase = .Detecting
    return true
}

connect :: proc(
a: ^Adapter,
host: string,
port: int,
nickname: string = "player",
password: string = "",
expected_srv_pub: ^[32]u8 = nil,
hint: Standard_Hint = .Auto,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: Chunk_Codec_Hooks = {},
) -> bool {
    mem_adapter_init(a, host, nickname, password, rules_dir, expected_srv_pub, block_lookup, chunk_codec)
    a.port              = port
    a.hint              = hint
    a.detect_started_ms = res_now_ms()

    tr, ok := resolve_builtin_translator(hint)
    if !ok || !start_with_translator(a, tr) {
        if hint == .Auto {
        // Fallback на второй стандарт (Minecraft)
            if mc_tr, mc_ok := resolve_builtin_translator(.Minecraft); mc_ok && start_with_translator(a, mc_tr) {
                on_standard_recognized(a, .Minecraft)
                return true
            }
        }
        disconnect(a)
        return false
    }

    a.phase = .Detecting
    if hint == .Lundragenion_V1 && !a.drv.auth_cfg.enabled {
        on_standard_recognized(a, .Lundragenion_V1)
    } else if hint == .Minecraft {
        on_standard_recognized(a, .Minecraft)
    }
    return true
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
    if a.phase == .Detecting && a.hint == .Auto && a.translator.standard == .Lundragenion_V1 {
        if res_now_ms() - a.detect_started_ms >= DETECT_PROBE_TIMEOUT_MS && a.drv.active {
            res_transport_stop(a)
            if mc_tr, ok := resolve_builtin_translator(.Minecraft); ok && start_with_translator(a, mc_tr) {
                on_standard_recognized(a, .Minecraft)
            } else {
                mem_push_event(a, Event_Disconnected{})
                a.phase = .Disconnected
                return
            }
        }
    }

    if !a.drv.active || !a.has_translator do return

    switch a.drv.kind {
    case .UDP: network.inbox_pull_client(&a.drv.inbox, &a.drv.udp_conn)
    case .TCP: network.inbox_pull_tcp_client(&a.drv.inbox, &a.drv.tcp_conn)
    }
    defer network.inbox_clear(&a.drv.inbox)

    rx := Translator_Emit_Ctx{
        adapter         = a,
        rules           = &a.rules,
        emit_event      = mem_push_event,
        emit_chunk      = orch_push_chunk_event,
        emit_chunk_4d   = mem_push_chunk_4d_event_copy,
        emit_chat       = mem_push_chat_event,
        emit_inv_sync   = mem_push_inventory_sync,
        emit_item_name  = mem_push_item_name,
        emit_mat_def    = mem_push_material_def,
        emit_bp_def     = mem_push_blueprint_def,
        emit_blk_batch  = mem_push_block_batch_delta,
        emit_chest_open = mem_push_chest_open,
        emit_morph_sync = mem_push_morph_sync,
    }

    should_stop := false
    {
        switch a.drv.kind {
        case .UDP: network.inbox_pull_client(&a.drv.inbox, &a.drv.udp_conn)
        case .TCP: network.inbox_pull_tcp_client(&a.drv.inbox, &a.drv.tcp_conn)
        }
        defer network.inbox_clear(&a.drv.inbox)

        for &ev in a.drv.inbox.events {
            #partial switch ev.type {
            case .Data_Received:
                payload := ev.payload
                if a.drv.auth_cfg.enabled {
                    if !a.auth_sess.active {
                        _ = adapter_handle_auth_packet(a, payload)
                        if a.phase == .Disconnected {
                            should_stop = true
                            break
                        }
                        continue
                    }
                    mem_ensure_crypto_scratch(a, len(payload))
                    plain, d_ok := auth.session_open(&a.auth_sess, ev.channel, payload, a.drv.crypto_scratch[:])
                    if !d_ok do continue
                    payload = plain
                }

                recognized := a.translator.on_recv(a.translator.user_ctx, ev.channel, payload, rx)
                if recognized && a.phase == .Detecting {
                    on_standard_recognized(a, a.translator.standard)
                }
                if a.phase == .Disconnected {
                    should_stop = true
                }

            case .Client_Disconnected:
                if a.phase == .Connected || a.phase == .Detecting {
                    fmt.eprintln("[net_adapter] Сервер не отвечает (таймаут UDP)")
                    mem_push_event(a, Event_Disconnected{})
                    a.phase = .Disconnected
                    should_stop = true
                }
            }
            if should_stop do break
        }
    }
    if should_stop {
        res_transport_stop(a)
    }
}

send :: proc(a: ^Adapter, cmd: Client_Cmd) {
    if a.phase != .Connected do return
    mem_queue_cmd(a, cmd)
}

flush :: proc(a: ^Adapter) {
    if a.phase == .Connected && a.drv.active && a.has_translator {
        tx := Translator_Send_Ctx{adapter = a, rules = &a.rules, send_wire = adapter_queue_wire}
        for &cmd in a.out_cmds {
            a.translator.on_send(a.translator.user_ctx, cmd, tx)
        }
        adapter_flush_transport(a)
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
password: string = "",
expected_srv_pub: ^[32]u8 = nil,
hint: Standard_Hint = .Auto,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: Chunk_Codec_Hooks = {},
) -> bool {
    box^ = {}
    if !connect(&box.adapter, host, port, nickname, password, expected_srv_pub, hint, rules_dir, block_lookup, chunk_codec) {
        return false
    }
    return io_box_start_rings(box, host, port)
}

io_box_connect_with_translator :: proc(
box: ^IO_Box,
translator: Protocol_Translator,
host: string,
port: int,
nickname: string = "player",
password: string = "",
expected_srv_pub: ^[32]u8 = nil,
rules_dir := DEFAULT_PROTOCOLS_DIR,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: Chunk_Codec_Hooks = {},
) -> bool {
    box^ = {}
    if !connect_with_translator(&box.adapter, translator, host, port, nickname, password, expected_srv_pub, rules_dir, block_lookup, chunk_codec) {
        return false
    }
    return io_box_start_rings(box, host, port)
}

@(private = "file")
io_box_start_rings :: proc(box: ^IO_Box, host: string, port: int) -> bool {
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
    if io_box_phase(box) != .Connected do return false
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
            if !op_spsc_push(&box.rx_chunks, ch) do break
        } else {
            if !op_spsc_push(&box.rx_ctrl, ev) do break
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
        if a.phase == .Disconnected {
            _ = io_box_drain_adapter_events(box)
            time.sleep(5 * time.Millisecond)
            mem_temp_reset()
            continue
        }
        did_work := false
        if box.pending_idx == len(a.events) {
            poll_step(a)
            sync.atomic_store_explicit(&box.atomic_phase, u32(a.phase), .Release)
            sync.atomic_store_explicit(&box.atomic_standard, u32(a.standard), .Release)
        }
        if io_box_drain_adapter_events(box) do did_work = true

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
        if a.phase == .Connected do flush(a)
        else do mem_cmds_clear(a)

        if !did_work do time.sleep(500 * time.Microsecond)
        mem_temp_reset()
    }
}