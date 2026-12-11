package net_adapter

import "core:encoding/json"
import "core:fmt"
import "core:time"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "../../server_io"

import ct "../contracts"
import "../../network"

// ============================================================================
// [Memory :: Physical]
// ============================================================================

mem_adapter_init :: proc(
a: ^Adapter,
host, nickname, rules_dir: string,
block_lookup: ct.Block_Lookup_View = {},
chunk_codec: server_io.Chunk_Codec_Hooks = {},
) {
    mem_adapter_destroy(a)
    a.host          = strings.clone(host)
    a.nickname      = strings.clone(nickname)
    a.rules_dir     = strings.clone(rules_dir)
    a.block_lookup  = block_lookup
    a.chunk_codec   = chunk_codec
    a.chunk_scratch = make([]u16, ct.CHUNK_BLOCK_COUNT)
    a.events        = make([dynamic]Client_Event, 0, 64)
    a.out_cmds      = make([dynamic]Client_Cmd, 0, 64)
}

mem_adapter_destroy :: proc(a: ^Adapter) {
    if a == nil do return
    mem_events_clear(a)
    mem_cmds_clear(a)
    delete(a.events)
    delete(a.out_cmds)
    delete(a.chunk_scratch)
    mem_rules_destroy(&a.rules)
    delete(a.host)
    delete(a.nickname)
    delete(a.rules_dir)
    a^ = {}
}

mem_free_event :: proc(ev: ^Client_Event) {
    if ev == nil do return
    #partial switch v in ev^ {
    case Event_Chunk_Data: delete(v.blocks)
    case Event_Chat:       delete(v.message)
    }
}

mem_free_cmd :: proc(cmd: ^Client_Cmd) {
    if cmd == nil do return
    #partial switch v in cmd^ {
    case Cmd_Chat: delete(v.message)
    }
}

mem_events_clear :: proc(a: ^Adapter) {
    if a == nil do return
    for &ev in a.events {
        mem_free_event(&ev)
    }
    clear(&a.events)
}

mem_cmds_clear :: proc(a: ^Adapter) {
    if a == nil do return
    for &cmd in a.out_cmds {
        mem_free_cmd(&cmd)
    }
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

mem_spsc_init :: proc(r: ^SPSC_Ring($T), capacity: int) -> bool {
    if capacity <= 0 || (capacity & (capacity - 1)) != 0 {
        return false
    }
    slots, err := make([]T, capacity)
    if err != .None {
        return false
    }
    sync.atomic_store_explicit(&r.head.val, 0, .Relaxed)
    sync.atomic_store_explicit(&r.tail.val, 0, .Relaxed)
    r.cap = u64(capacity)
    r.mask = u64(capacity - 1)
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
    for &ev in box.ctrl_batch {
        mem_free_event(&ev)
    }
    clear(&box.ctrl_batch)
}

mem_io_box_push_ctrl_batch :: proc(box: ^IO_Box, ev: Client_Event) {
    append(&box.ctrl_batch, ev)
}

mem_io_box_clear_adapter_events_keep_owned :: proc(a: ^Adapter) {
    clear(&a.events)
}

mem_io_box_free_remaining_ring_items :: proc(box: ^IO_Box) {
// Прямое освобождение невыбранных элементов колец при остановленном воркере (0 вызовов Operations)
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

// В [Memory :: Physical]:
mem_l1_alloc_scratch :: proc(a: ^Adapter) {
    if a == nil do return
    if a.drv_l1.tx_scratch == nil {
        a.drv_l1.tx_scratch = make([dynamic]byte, 0, 2048)
    }
}

// В [Memory :: Resources]:
res_now_ms :: proc() -> i64 {
    return time.to_unix_nanoseconds(time.now()) / 1_000_000
}

res_l1_connect :: proc(a: ^Adapter, channels: []network.Channel_Config) -> bool {
    cfg := network.Net_Config{
        channels = channels,
    }
    ok: bool
    a.drv_l1.conn, ok = network.connect_to_server(a.host, a.port, cfg)
    if !ok do return false
    a.drv_l1.active = true
    return true
}

res_l1_stop :: proc(a: ^Adapter) {
    if a == nil do return
    if a.drv_l1.active {
        network.client_disconnect(&a.drv_l1.conn)
        network.inbox_destroy(&a.drv_l1.inbox)
        network.outbox_destroy(&a.drv_l1.outbox)
    }
    server_io.net_registry_exit(&a.drv_l1.reg)
    delete(a.drv_l1.tx_scratch)
    a.drv_l1 = {}
}

res_mc_dial_tcp :: proc(a: ^Adapter) -> bool {
    tcp, ok := network.tcp_connect(a.host, a.port)
    if !ok do return false
    a.drv_mc.tcp    = tcp
    a.drv_mc.active = true

    fmt.println("[net_adapter] TCP probe открыт для стандарта Minecraft")
    return true
}

res_mc_stop :: proc(a: ^Adapter) {
    if a == nil || !a.drv_mc.active do return
    network.tcp_client_close(&a.drv_mc.tcp)
    a.drv_mc = {}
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
// [Memory :: Exit] — Композиция освобождения ресурсов и памяти (zero-init safe)
// ============================================================================

disconnect :: proc(a: ^Adapter) {
    if a == nil do return
    res_l1_stop(a)
    res_mc_stop(a)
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