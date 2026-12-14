package main

import "../AspidTS/aspid_core"
import "gui"
import "net_adapter"
import "registers"
import "render"
import "world_client"
import "core:os"
import "core:fmt"
import "core:strings"

// ============================================================================
// [Memory :: Physical & Branch Lifecycle]
// ============================================================================

mem_client_init_storage :: proc(client: ^Client) {
    world_client.init(&client.world, world_client.CHUNK_LOAD_RADIUS)
    gui.gui_init(&client.gui)
    client.flags.storage_initialized = true
}

mem_client_reserve_draw_queues :: proc(client: ^Client) {
    reserve(&client.render_state.entity_draws, 64)
}

mem_client_push_entity_draw :: proc(client: ^Client, cmd: render.Entity_Draw_Cmd) {
    assert(len(client.render_state.entity_draws) < cap(client.render_state.entity_draws))
    append(&client.render_state.entity_draws, cmd)
}

mem_client_clear_entity_draws :: proc(client: ^Client) {
    clear(&client.render_state.entity_draws)
}

mem_free_player_verts :: proc(verts: [dynamic]render.Vertex) {
    delete(verts)
}

mem_free_net_chunk_blocks :: proc(blocks: []u16) {
    delete(blocks)
}

mem_client_reset_temp :: proc() {
    free_all(context.temp_allocator)
}

// Фаза Exit (строго LIFO и zero-init safe)
mem_client_exit :: proc(client: ^Client) {
    if client == nil do return

    if client.flags.sched_initialized {
        world_client.unbind_scheduler(&client.world)
        aspid_core.core_destroy(&client.sched_core)
        client.flags.sched_initialized = false
    }
    if client.flags.net_initialized {
        net_adapter.io_box_disconnect(&client.net)
        client.flags.net_initialized = false
    }
    if client.flags.render_initialized {
        render.shutdown_render(&client.render_state)
        client.flags.render_initialized = false
    }
    if client.flags.storage_initialized {
        gui.gui_destroy(&client.gui)
        world_client.destroy(&client.world)
        client.flags.storage_initialized = false
    }
    if client.flags.blocks_initialized {
        registers.blocks_exit(&client.blocks_state)
        client.flags.blocks_initialized = false
    }
}


KNOWN_SERVERS_PATH :: "resources/known_servers.txt"

res_known_servers_read :: proc() -> ([]u8, bool) {
    if !os.exists(KNOWN_SERVERS_PATH) do return nil, false
    raw, err := os.read_entire_file(KNOWN_SERVERS_PATH, context.temp_allocator)
    return raw, err == nil
}

res_known_servers_write :: proc(data: []u8) {
    _ = os.write_entire_file(KNOWN_SERVERS_PATH, data)
}

mem_client_set_inventory :: proc(client: ^Client, exts: []net_adapter.Inventory_Ext_Data, slots: []net_adapter.Item_Slot_Data) {
    resize(&client.inv_extensions, len(exts))
    if len(exts) > 0 do copy(client.inv_extensions[:], exts)
    resize(&client.inv_slots, len(slots))
    if len(slots) > 0 do copy(client.inv_slots[:], slots)
}