package gpu_mem

vram_alloc :: proc(a: ^Vram_Allocator, size, align: u32) -> (offset: u32, ok: bool) {
    for &b, i in a.free_list {
        start := (b.offset + align - 1) & ~(align - 1)
        pad := start - b.offset
        if b.size < pad + size do continue

        tail_off := start + size
        tail_size := b.size - pad - size

        switch {
        case pad > 0 && tail_size > 0:
            b.size = pad
            inject_at(&a.free_list, i + 1, Vram_Block{tail_off, tail_size})
        case pad > 0:
            b.size = pad
        case tail_size > 0:
            b.offset = tail_off
            b.size = tail_size
        case:
            ordered_remove(&a.free_list, i)
        }
        return start, true
    }
    return 0, false
}

vram_free :: proc(a: ^Vram_Allocator, offset, size: u32) {
    i := 0
    for i < len(a.free_list) && a.free_list[i].offset < offset do i += 1
    inject_at(&a.free_list, i, Vram_Block{offset, size})

    if i + 1 < len(a.free_list) && a.free_list[i].offset + a.free_list[i].size == a.free_list[i + 1].offset {
        a.free_list[i].size += a.free_list[i + 1].size
        ordered_remove(&a.free_list, i + 1)
    }
    if i > 0 && a.free_list[i - 1].offset + a.free_list[i - 1].size == a.free_list[i].offset {
        a.free_list[i - 1].size += a.free_list[i].size
        ordered_remove(&a.free_list, i)
    }
}