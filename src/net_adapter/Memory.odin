package net_adapter

import "core:crypto"
import "core:encoding/json"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import ct "../contracts"
import "../../auth"
import "../../network"

// ============================================================================
// [Memory :: Physical]
// ============================================================================

mem_adapter_init :: proc(
a: ^Adapter,
host, nickname, password, rules_dir: string,
expected_srv_pub: ^[32]u8 = nil,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: Chunk_Codec_Hooks = {},
) {
    mem_adapter_destroy(a)
    a.host          = strings.clone(host)
    a.nickname      = strings.clone(nickname)
    a.password      = strings.clone(password)
    a.rules_dir     = strings.clone(rules_dir)
    if expected_srv_pub != nil {
        a.has_expected_srv_pub = true
        a.expected_srv_pub     = expected_srv_pub^
    }
    a.block_lookup  = block_lookup
    a.chunk_codec   = chunk_codec
    a.chunk_scratch = make([]u16, ct.CHUNK_BLOCK_COUNT)
    a.events        = make([dynamic]Client_Event, 0, 64)
    a.out_cmds      = make([dynamic]Client_Cmd, 0, 64)
    a.drv.crypto_scratch = make([dynamic]byte, network.MAX_MESSAGE_SIZE + auth.AUTH_AEAD_OVERHEAD)
}

mem_clear_password :: proc(a: ^Adapter) {
    if a == nil || len(a.password) == 0 do return
    crypto.zero_explicit(raw_data(a.password), len(a.password))
    delete(a.password)
    a.password = ""
}

mem_adapter_destroy :: proc(a: ^Adapter) {
    if a == nil do return
    mem_clear_password(a)
    mem_events_clear(a)
    mem_cmds_clear(a)
    delete(a.events)
    delete(a.out_cmds)
    delete(a.chunk_scratch)
    delete(a.drv.crypto_scratch)
    mem_rules_destroy(&a.rules)
    delete(a.host)
    delete(a.nickname)
    delete(a.rules_dir)
    a^ = {}
}

mem_free_event :: proc(ev: ^Client_Event) {
    if ev == nil do return
    #partial switch v in ev^ {
    case Event_Chunk_Data:           delete(v.blocks)
    case Event_Chunk_4D_Data:        delete(v.blocks)
    case Event_Chat:                 delete(v.message)
    case Event_Auth_Failed:          delete(v.reason)
    case Event_Inventory_Sync:       delete(v.extensions); delete(v.slots)
    case Event_Item_Def_Name:        delete(v.name)
    case Event_Material_Def_Sync:    delete(v.name)
    case Event_Blueprint_Def_Sync:   delete(v.name); delete(v.ingredients)
    case Event_Block_Batch_Delta:    delete(v.deltas)
    case Event_Chest_Open:           delete(v.slots)
    case Event_Entity_Morphology_Sync: delete(v.parts)
    }
}

mem_push_chunk_4d_event_copy :: proc(a: ^Adapter, coord: [4]i32, blocks_morton: []u16) {
    append(&a.events, Event_Chunk_4D_Data{coord = coord, blocks = slice.clone(blocks_morton)})
}

mem_push_item_name :: proc(a: ^Adapter, id: u16, name: string) {
    append(&a.events, Event_Item_Def_Name{id = id, name = strings.clone(name)})
}

mem_push_material_def :: proc(a: ^Adapter, id: u32, name: string, raw: [16]f32) {
    append(&a.events, Event_Material_Def_Sync{id = id, name = strings.clone(name), raw = raw})
}

mem_push_blueprint_def :: proc(a: ^Adapter, id: u16, min_depth: u8, res_id, res_cnt: u16, name: string, ingr: []Wire_Blueprint_Ingr_Data) {
    append(&a.events, Event_Blueprint_Def_Sync{
        id = id, min_depth = min_depth, result_item_id = res_id, result_count = res_cnt,
        name = strings.clone(name), ingredients = slice.clone(ingr),
    })
}

mem_push_block_batch_delta :: proc(a: ^Adapter, deltas: []Event_Block_Delta) {
    append(&a.events, Event_Block_Batch_Delta{deltas = slice.clone(deltas)})
}

mem_push_chest_open :: proc(a: ^Adapter, coord: [4]i64, kind: u8, is_paired: bool, slots: []Item_Slot_Data) {
    append(&a.events, Event_Chest_Open{
        coord = coord, kind = kind, is_paired = is_paired, slots = slice.clone(slots),
    })
}

mem_push_morph_sync :: proc(a: ^Adapter, entity_id, soul_id: u32, soma: Soma_Data, parts: []Body_Part_Data) {
    append(&a.events, Event_Entity_Morphology_Sync{
        entity_id = entity_id, soul_id = soul_id, soma = soma, parts = slice.clone(parts),
    })
}

mem_push_inventory_sync :: proc(a: ^Adapter, sel_ext: u32, sel_local: u16, exts: []Inventory_Ext_Data, slots: []Item_Slot_Data) {
    append(&a.events, Event_Inventory_Sync{
        selected_ext   = sel_ext,
        selected_local = sel_local,
        extensions     = slice.clone(exts),
        slots          = slice.clone(slots),
    })
}

mem_free_cmd :: proc(cmd: ^Client_Cmd) {
    if cmd == nil do return
    #partial switch v in cmd^ {
    case Cmd_Chat: delete(v.message)
    }
}

mem_events_clear :: proc(a: ^Adapter) {
    if a == nil do return
    for &ev in a.events do mem_free_event(&ev)
    clear(&a.events)
}

mem_cmds_clear :: proc(a: ^Adapter) {
    if a == nil do return
    for &cmd in a.out_cmds do mem_free_cmd(&cmd)
    clear(&a.out_cmds)
}

mem_rules_destroy :: proc(r: ^Conversion_Rules) {
    if r == nil do return
    delete(r.block_remap)
    r^ = {}
}

mem_rules_init_defaults :: proc(r: ^Conversion_Rules, defaults: Conversion_Rules) {
    mem_rules_destroy(r)
    r^ = defaults
    r.block_remap = make(map[u32]u16)
}

mem_rules_set_remap :: proc(r: ^Conversion_Rules, ext_id: u32, blk_id: u16) {
    r.block_remap[ext_id] = blk_id
}

mem_push_event :: proc(a: ^Adapter, ev: Client_Event) {
    append(&a.events, ev)
}

mem_push_chunk_event_copy :: proc(a: ^Adapter, coord: [3]i32, blocks_morton: []u16) {
    append(&a.events, Event_Chunk_Data{
        coord  = coord,
        blocks = slice.clone(blocks_morton),
    })
}

mem_push_chat_event :: proc(a: ^Adapter, msg: string) {
    append(&a.events, Event_Chat{message = strings.clone(msg)})
}

mem_push_auth_failed :: proc(a: ^Adapter, status: auth.Client_Auth_Status, reason: string) {
    append(&a.events, Event_Auth_Failed{
        status = status,
        reason = strings.clone(reason),
    })
}

mem_clone_cmd :: proc(cmd: Client_Cmd) -> Client_Cmd {
    out := cmd
    if c, is_chat := cmd.(Cmd_Chat); is_chat {
        out = Cmd_Chat{message = strings.clone(c.message)}
    }
    return out
}

mem_queue_cmd :: proc(a: ^Adapter, cmd: Client_Cmd) {
    append(&a.out_cmds, mem_clone_cmd(cmd))
}

mem_append_out_cmd :: proc(a: ^Adapter, cmd: Client_Cmd) {
    append(&a.out_cmds, cmd)
}

mem_ensure_crypto_scratch :: proc(a: ^Adapter, need: int) {
    if a != nil && len(a.drv.crypto_scratch) < need {
        resize(&a.drv.crypto_scratch, need)
    }
}

mem_spsc_init :: proc(r: ^SPSC_Ring($T), capacity: int) -> bool {
    if capacity <= 0 || (capacity & (capacity - 1)) != 0 do return false
    slots, err := make([]T, capacity)
    if err != .None do return false
    sync.atomic_store_explicit(&r.head.val, 0, .Relaxed)
    sync.atomic_store_explicit(&r.tail.val, 0, .Relaxed)
    r.cap   = u64(capacity)
    r.mask  = u64(capacity - 1)
    r.slots = slots
    return true
}

mem_spsc_destroy :: proc(r: ^SPSC_Ring($T)) {
    if r == nil do return
    delete(r.slots)
    r^ = {}
}

mem_io_box_alloc_rings :: proc(box: ^IO_Box, host: string) -> bool {
    if !mem_spsc_init(&box.rx_ctrl, IO_CTRL_RING_CAP) ||
    !mem_spsc_init(&box.rx_chunks, IO_CHUNK_RING_CAP) ||
    !mem_spsc_init(&box.tx_cmds, IO_CMD_RING_CAP) {
        mem_spsc_destroy(&box.rx_ctrl)
        mem_spsc_destroy(&box.rx_chunks)
        mem_spsc_destroy(&box.tx_cmds)
        return false
    }
    box.host = strings.clone(host)
    box.ctrl_batch = make([dynamic]Client_Event, 0, 64)
    return true
}

mem_io_box_clear_ctrl_batch :: proc(box: ^IO_Box) {
    if box == nil do return
    for &ev in box.ctrl_batch do mem_free_event(&ev)
    clear(&box.ctrl_batch)
}

mem_io_box_push_ctrl_batch :: proc(box: ^IO_Box, ev: Client_Event) {
    append(&box.ctrl_batch, ev)
}

mem_io_box_clear_adapter_events_keep_owned :: proc(a: ^Adapter) {
    clear(&a.events)
}

mem_io_box_free_remaining_ring_items :: proc(box: ^IO_Box) {
    if len(box.rx_ctrl.slots) > 0 {
        h := sync.atomic_load_explicit(&box.rx_ctrl.head.val, .Relaxed)
        t := sync.atomic_load_explicit(&box.rx_ctrl.tail.val, .Acquire)
        for h < t {
            ev := &box.rx_ctrl.slots[h & box.rx_ctrl.mask]
            mem_free_event(ev)
            h += 1
        }
    }
    if len(box.rx_chunks.slots) > 0 {
        h := sync.atomic_load_explicit(&box.rx_chunks.head.val, .Relaxed)
        t := sync.atomic_load_explicit(&box.rx_chunks.tail.val, .Acquire)
        for h < t {
            ch := box.rx_chunks.slots[h & box.rx_chunks.mask]
            delete(ch.blocks)
            h += 1
        }
    }
    if len(box.tx_cmds.slots) > 0 {
        h := sync.atomic_load_explicit(&box.tx_cmds.head.val, .Relaxed)
        t := sync.atomic_load_explicit(&box.tx_cmds.tail.val, .Acquire)
        for h < t {
            cmd := &box.tx_cmds.slots[h & box.tx_cmds.mask]
            mem_free_cmd(cmd)
            h += 1
        }
    }
}

mem_temp_reset :: proc() {
    free_all(context.temp_allocator)
}

// ============================================================================
// [Memory :: Resources]
// ============================================================================

res_file_read :: proc(path: string) -> (data: []u8, exists: bool, ok: bool) {
    if len(path) == 0 || !os.exists(path) do return nil, false, false
    raw, err := os.read_entire_file_from_path(path, context.allocator)
    if err != nil do return nil, true, false
    return raw, true, true
}

res_file_free :: proc(data: []u8) {
    if data != nil do delete(data)
}

res_json_parse :: proc(data: []u8) -> (root: json.Value, ok: bool) {
    val, jerr := json.parse(data)
    if jerr != .None do return nil, false
    return val, true
}

res_json_free :: proc(root: ^json.Value) {
    if root != nil && root^ != nil {
        json.destroy_value(root^)
        root^ = nil
    }
}

res_now_ms :: proc() -> i64 {
    return time.to_unix_nanoseconds(time.now()) / 1_000_000
}

res_transport_open :: proc(a: ^Adapter, kind: Transport_Kind, channels: []network.Channel_Config) -> bool {
    a.drv.kind = kind
    switch kind {
    case .UDP:
        cfg := network.Net_Config{channels = channels}
        ok: bool
        a.drv.udp_conn, ok = network.connect_to_server(a.host, a.port, cfg)
        if !ok do return false
    case .TCP:
        ok: bool
        a.drv.tcp_conn, ok = network.tcp_connect(a.host, a.port)
        if !ok do return false
    }
    a.drv.active = true
    return true
}

res_transport_stop :: proc(a: ^Adapter) {
    if a == nil do return
    if a.drv.active {
        switch a.drv.kind {
        case .UDP: network.client_disconnect(&a.drv.udp_conn)
        case .TCP: network.tcp_client_close(&a.drv.tcp_conn)
        }
        network.inbox_destroy(&a.drv.inbox)
        network.outbox_destroy(&a.drv.outbox)
        a.drv.active = false
    }
    crypto.zero_explicit(&a.auth_hs, size_of(a.auth_hs))
    auth.session_destroy(&a.auth_sess)
    if a.has_translator && a.translator.destroy_proto != nil {
        a.translator.destroy_proto(a.translator.user_ctx)
    }
    a.has_translator = false
    a.translator     = {}
    a.drv.auth_cfg   = {}
}

res_io_box_start_worker :: proc(box: ^IO_Box, entry: proc(^IO_Box)) -> bool {
    box.worker = thread.create_and_start_with_poly_data(box, entry)
    return box.worker != nil
}

res_io_box_stop_worker :: proc(box: ^IO_Box) {
    if box == nil || box.worker == nil do return
    sync.atomic_store_explicit(&box.stop_flag, 1, .Release)
    thread.join(box.worker)
    thread.destroy(box.worker)
    box.worker = nil
}

// ============================================================================
// [Memory :: Exit]
// ============================================================================

disconnect :: proc(a: ^Adapter) {
    if a == nil do return
    res_transport_stop(a)
    mem_adapter_destroy(a)
}

io_box_disconnect :: proc(box: ^IO_Box) {
    if box == nil do return
    res_io_box_stop_worker(box)

    mem_io_box_clear_ctrl_batch(box)
    delete(box.ctrl_batch)

    for i in box.pending_idx ..< len(box.adapter.events) {
        mem_free_event(&box.adapter.events[i])
    }
    mem_io_box_clear_adapter_events_keep_owned(&box.adapter)

    mem_io_box_free_remaining_ring_items(box)
    mem_spsc_destroy(&box.rx_ctrl)
    mem_spsc_destroy(&box.rx_chunks)
    mem_spsc_destroy(&box.tx_cmds)

    disconnect(&box.adapter)
    delete(box.host)
    box^ = {}
}