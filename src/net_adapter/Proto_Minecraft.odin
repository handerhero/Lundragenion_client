package net_adapter

import "../../network"

translator_minecraft :: proc() -> Protocol_Translator {
    return Protocol_Translator{
        standard      = .Minecraft,
        transport     = .TCP,
        init_proto    = mc_init,
        destroy_proto = mc_destroy,
        on_connected  = mc_on_connected,
        on_recv       = mc_translate_in,
        on_send       = mc_translate_out,
    }
}

@(private = "file") mc_init :: proc(ctx: rawptr, cc: Chunk_Codec_Hooks, out_ch: []network.Channel_Config) -> (int, Auth_Wire_Config, bool) { return 0, {}, true }
@(private = "file") mc_destroy :: proc(ctx: rawptr) {}
@(private = "file") mc_on_connected :: proc(ctx: rawptr, nick: string, tx: Translator_Send_Ctx) {}
@(private = "file") mc_translate_in :: proc(ctx: rawptr, ch: u8, payload: []byte, rx: Translator_Emit_Ctx) -> bool { return false }
@(private = "file") mc_translate_out :: proc(ctx: rawptr, cmd: Client_Cmd, tx: Translator_Send_Ctx) {}