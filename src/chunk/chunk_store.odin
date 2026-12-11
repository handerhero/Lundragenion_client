package chunk

// =====================================================================
// ЕДИНОЕ ХРАНИЛИЩЕ ЧАНКОВ (клиент и сервер).
//
//   * Память выдаётся по одному чанку из store.allocator (блок 64 KiB, выравнивание 128 + заголовок):
//     чанков можно хранить, пока хватает ОЗУ — арен фиксированного размера нет.
//   * Освобождённые блоки и заголовки (chunk_remove) попадают в небольшой кэш и переиспользуются без
//     обращения к аллокатору; сверх FREE_*_KEEP возвращаются системе.
//   * Нехватка памяти — не assert и не падение: chunk_create / chunk_ensure вернут nil и выведут
//     сообщение (не чаще раза на 1000 отказов). Вызывающий код ОБЯЗАН проверять результат на nil.
//   * Необязательный мягкий потолок chunk_store_set_limit(store, байт) — чтобы не дойти до OOM-killer'а
//     (на Linux malloc из-за overcommit почти никогда не возвращает nil, процесс просто убивают).
// =====================================================================

import "core:fmt"
import "core:mem"

CHUNK_ALIGN        :: 128
CHUNK_RECORD_BYTES :: CHUNK_BYTES + size_of(Chunk_Header) // память на один чанк
FREE_TILES_KEEP    :: 256                                 // кэш освобождённых блоков (16 MiB)
FREE_HEADERS_KEEP  :: 1024                                // кэш освобождённых заголовков

Chunk_Store :: struct {
    allocator:    mem.Allocator,
    lookup:       map[Chunk_Coord]^Chunk_Header,
    free_headers: [dynamic]^Chunk_Header,
    free_tiles:   [dynamic]^Chunk_Tiles,
    limit_bytes:  int, // 0 = без ограничения

    // статистика
    bytes_used:    int, // память под живые чанки
    created_total: u64,
    removed_total: u64,
    failed_total:  u64, // отказы выделения памяти
    last_fail_log: u64,
}

chunk_store_init :: proc(store: ^Chunk_Store, allocator := context.allocator) {
    store.allocator    = allocator
    store.lookup       = make(map[Chunk_Coord]^Chunk_Header, 1024, allocator)
    store.free_headers = make([dynamic]^Chunk_Header, allocator)
    store.free_tiles   = make([dynamic]^Chunk_Tiles, allocator)
}

chunk_store_destroy :: proc(store: ^Chunk_Store) {
    for _, hdr in store.lookup {
        free(hdr.tiles, store.allocator)
        free(hdr, store.allocator)
    }
    for tiles in store.free_tiles do free(tiles, store.allocator)
    for hdr in store.free_headers do free(hdr, store.allocator)
    delete(store.lookup)
    delete(store.free_tiles)
    delete(store.free_headers)
    store^ = {}
}

chunk_store_set_limit :: proc(store: ^Chunk_Store, limit_bytes: int) {
    store.limit_bytes = limit_bytes
}

chunk_store_count :: #force_inline proc(store: ^Chunk_Store) -> int {
    return len(store.lookup)
}

chunk_find :: #force_inline proc(store: ^Chunk_Store, coord: Chunk_Coord) -> ^Chunk_Header {
    hdr, ok := store.lookup[coord]
    return hdr if ok else nil
}

// Находит или создаёт чанк. created = true, если чанк только что создан.
// zero = false — не обнулять блок переиспользованной памяти (когда вызывающий сразу перезапишет все 64 KiB,
// например при загрузке региона с диска). nil — не хватило памяти (сообщение уже выведено).
chunk_ensure :: proc(store: ^Chunk_Store, coord: Chunk_Coord, zero := true) -> (hdr: ^Chunk_Header, created: bool) {
    if existing, found := store.lookup[coord]; found {
        return existing, false
    }

    if store.limit_bytes > 0 && store.bytes_used + CHUNK_RECORD_BYTES > store.limit_bytes {
        note_failure(store, coord)
        return nil, false
    }

    tiles := alloc_tiles(store, zero)
    if tiles == nil {
        note_failure(store, coord)
        return nil, false
    }

    new_hdr := alloc_header(store)
    if new_hdr == nil {
        release_tiles(store, tiles)
        note_failure(store, coord)
        return nil, false
    }

    new_hdr^ = Chunk_Header{coord = coord, tiles = tiles}
    store.lookup[coord] = new_hdr
    store.bytes_used += CHUNK_RECORD_BYTES
    store.created_total += 1
    return new_hdr, true
}

// Создаёт нулевой чанк. Если такой уже есть — возвращает существующий (содержимое не трогает).
chunk_create :: proc(store: ^Chunk_Store, coord: Chunk_Coord) -> ^Chunk_Header {
    hdr, _ := chunk_ensure(store, coord)
    return hdr
}

// Удаляет чанк; память уходит в кэш для повторного использования.
chunk_remove :: proc(store: ^Chunk_Store, coord: Chunk_Coord) -> bool {
    hdr, found := store.lookup[coord]
    if !found do return false

    delete_key(&store.lookup, coord)
    release_tiles(store, hdr.tiles)
    release_header(store, hdr)
    store.bytes_used -= CHUNK_RECORD_BYTES
    store.removed_total += 1
    return true
}

// ---------------------------------------------------------------------
// Внутреннее
// ---------------------------------------------------------------------

@(private = "file")
alloc_tiles :: proc(store: ^Chunk_Store, zero: bool) -> ^Chunk_Tiles {
    if len(store.free_tiles) > 0 {
        tiles := pop(&store.free_tiles)
        if zero do mem.zero(tiles, CHUNK_BYTES)
        return tiles
    }
    ptr, err := mem.alloc(CHUNK_BYTES, CHUNK_ALIGN, store.allocator) // свежая память — нулевая
    if err != nil || ptr == nil do return nil
    return (^Chunk_Tiles)(ptr)
}

@(private = "file")
release_tiles :: proc(store: ^Chunk_Store, tiles: ^Chunk_Tiles) {
    if len(store.free_tiles) < FREE_TILES_KEEP {
        append(&store.free_tiles, tiles)
    } else {
        free(tiles, store.allocator)
    }
}

@(private = "file")
alloc_header :: proc(store: ^Chunk_Store) -> ^Chunk_Header {
    if len(store.free_headers) > 0 {
        return pop(&store.free_headers)
    }
    hdr, err := new(Chunk_Header, store.allocator)
    if err != nil do return nil
    return hdr
}

@(private = "file")
release_header :: proc(store: ^Chunk_Store, hdr: ^Chunk_Header) {
    if len(store.free_headers) < FREE_HEADERS_KEEP {
        append(&store.free_headers, hdr)
    } else {
        free(hdr, store.allocator)
    }
}

@(private = "file")
note_failure :: proc(store: ^Chunk_Store, coord: Chunk_Coord) {
    store.failed_total += 1
    if store.failed_total == 1 || store.failed_total - store.last_fail_log >= 1000 {
        store.last_fail_log = store.failed_total
        reason := "закончилась память (ОЗУ)" if store.limit_bytes == 0 else "достигнут лимит хранилища"
        fmt.eprintln(
            "[chunk_store] не удалось создать чанк", coord, "—", reason,
            "| занято", store.bytes_used / (1024 * 1024), "MiB, чанков", len(store.lookup),
            "| отказов всего", store.failed_total,
        )
    }
}
