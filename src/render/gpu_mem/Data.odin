package gpu_mem

Vram_Block :: struct {
    offset, size: u32,
}

Vram_Allocator :: struct {
    free_list: [dynamic]Vram_Block,
    capacity:  u32,
}