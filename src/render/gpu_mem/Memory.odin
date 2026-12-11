package gpu_mem

vram_init :: proc(a: ^Vram_Allocator, capacity: u32) {
    a.capacity = capacity
    if cap(a.free_list) < 1024 {
        reserve(&a.free_list, 1024)
    }
    clear(&a.free_list)
    append(&a.free_list, Vram_Block{0, capacity})
}

vram_reset :: proc(a: ^Vram_Allocator) {
    vram_init(a, a.capacity)
}

vram_destroy :: proc(a: ^Vram_Allocator) {
    delete(a.free_list)
    a^ = {}
}