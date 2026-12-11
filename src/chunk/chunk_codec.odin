package chunk

import "core:mem"

CODEC_MAX_PALETTE    :: 4096
CODEC_HT_SIZE        :: 8192 // степень двойки >= 2 * CODEC_MAX_PALETTE
CODEC_HDR_BYTES      :: 3    // u16 pal_len + u8 mode_and_bits
CODEC_FLAG_SPLIT_RLE :: u8(0x80)
CODEC_BITS_MASK      :: u8(0x1F)
CODEC_MAX_ENCODED    :: CODEC_HDR_BYTES + CHUNK_BYTES

// ~200 KiB; один экземпляр на воркер/поток (или через temp_allocator) — безопасно для стека Windows
Chunk_Codec_Scratch :: struct {
    palette:    [CODEC_MAX_PALETTE]u16,
    indices:    [CHUNK_BLOCK_COUNT]u16,
    rle_counts: [CHUNK_BLOCK_COUNT]u8,
    rle_vals:   [CHUNK_BLOCK_COUNT]u16,
    ht_keys:    [CODEC_HT_SIZE]u16,
    ht_vals:    [CODEC_HT_SIZE]u16, // 0 = пусто, иначе palette_idx + 1
}

@(private = "file")
write_u16_le :: #force_inline proc "contextless" (dst: []u8, v: u16) {
    dst[0] = u8(v)
    dst[1] = u8(v >> 8)
}

@(private = "file")
read_u16_le :: #force_inline proc "contextless" (src: []u8) -> u16 {
    return u16(src[0]) | (u16(src[1]) << 8)
}

@(private = "file")
write_u32_le :: #force_inline proc "contextless" (dst: []u8, v: u32) {
    dst[0] = u8(v)
    dst[1] = u8(v >> 8)
    dst[2] = u8(v >> 16)
    dst[3] = u8(v >> 24)
}

@(private = "file")
read_u32_le :: #force_inline proc "contextless" (src: []u8) -> u32 {
    return u32(src[0]) | (u32(src[1]) << 8) | (u32(src[2]) << 16) | (u32(src[3]) << 24)
}

@(private = "file")
palette_bits_needed :: #force_inline proc "contextless" (count: int) -> u8 {
    if count <= 1 do return 0
        bits: u8 = 1
        cap := 2
        for cap < count {
            bits += 1
            cap <<= 1
        }
        return bits
}

@(private = "file")
pack_u16_bits :: proc "contextless" (src: []u16, bits: u8, dst: []u8) -> int {
    acc: u64 = 0
    bit_count: uint = 0
    b_u := uint(bits)
    out_pos := 0
    for v in src {
        acc |= u64(v) << bit_count
        bit_count += b_u
        for bit_count >= 8 {
            dst[out_pos] = u8(acc)
            out_pos += 1
            acc >>= 8
            bit_count -= 8
        }
    }
    if bit_count > 0 {
        dst[out_pos] = u8(acc)
        out_pos += 1
    }
    return out_pos
}

@(private = "file")
encode_raw_fallback :: proc "contextless" (blocks_bytes: []u8, dst: []u8) -> (encoded: []u8, ok: bool) {
    total := CODEC_HDR_BYTES + CHUNK_BYTES
    if len(dst) < total do return nil, false
        write_u16_le(dst[0:2], 0)
        dst[2] = 16
        mem.copy(&dst[CODEC_HDR_BYTES], raw_data(blocks_bytes), CHUNK_BYTES)
        return dst[:total], true
}

// Адаптивное кодирование: Uniform (5 Б) / Palette+BitPack / Palette+SplitRLE / Raw fallback
chunk_encode_blocks :: proc(
    blocks: []u16,
    dst: []u8,
    scratch: ^Chunk_Codec_Scratch = nil,
) -> (encoded: []u8, ok: bool) {
    if len(blocks) != CHUNK_BLOCK_COUNT || len(dst) < CODEC_HDR_BYTES + 2 do return nil, false

        sc := scratch
        if sc == nil {
            sc = new(Chunk_Codec_Scratch, context.temp_allocator)
        }
        mem.zero_slice(sc.ht_vals[:])

        too_many := false

        last_b := blocks[0]
        sc.palette[0] = last_b
        pal_len := 1
        h0 := (u32(last_b) * 0x9E3779B1) & (CODEC_HT_SIZE - 1)
        sc.ht_keys[h0] = last_b
        sc.ht_vals[h0] = 1
        last_idx: u16 = 0
        sc.indices[0] = 0

        run_len: u32 = 1
        run_count := 0

        for i in 1 ..< CHUNK_BLOCK_COUNT {
            b := blocks[i]
            if b == last_b {
                sc.indices[i] = last_idx
                if run_len == 256 {
                    sc.rle_counts[run_count] = 255
                    sc.rle_vals[run_count] = last_idx
                    run_count += 1
                    run_len = 1
                } else {
                    run_len += 1
                }
                continue
            }

            // Закрываем текущую серию
            sc.rle_counts[run_count] = u8(run_len - 1)
            sc.rle_vals[run_count] = last_idx
            run_count += 1
            run_len = 1

            h := (u32(b) * 0x9E3779B1) & (CODEC_HT_SIZE - 1)
            found := false
            idx: u16 = 0
            for _ in 0 ..< CODEC_HT_SIZE {
                v := sc.ht_vals[h]
                if v == 0 do break
                    if sc.ht_keys[h] == b {
                        idx = v - 1
                        found = true
                        break
                    }
                    h = (h + 1) & (CODEC_HT_SIZE - 1)
            }
            if !found {
                if pal_len >= CODEC_MAX_PALETTE {
                    too_many = true
                    break
                }
                idx = u16(pal_len)
                sc.palette[pal_len] = b
                pal_len += 1
                sc.ht_keys[h] = b
                sc.ht_vals[h] = idx + 1
            }

            last_b = b
            last_idx = idx
            sc.indices[i] = idx
        }

        if too_many {
            return encode_raw_fallback(mem.slice_to_bytes(blocks), dst)
        }

        // Финальная серия
        sc.rle_counts[run_count] = u8(run_len - 1)
        sc.rle_vals[run_count] = last_idx
        run_count += 1

        // Однородный чанк (весь из 1 типа блока) — 5 байт
        if pal_len == 1 {
            write_u16_le(dst[0:2], 1)
            dst[2] = 0
            write_u16_le(dst[3:5], sc.palette[0])
            return dst[:5], true
        }

        bits := palette_bits_needed(pal_len)
        pal_bytes := pal_len * size_of(u16)

        bitpack_payload := (CHUNK_BLOCK_COUNT * int(bits) + 7) / 8
        rle_vals_bytes := (run_count * int(bits) + 7) / 8
        rle_payload := size_of(u32) + run_count + rle_vals_bytes

        // Переключаемся на SplitRLE, если он сокращает payload минимум на ~30%
        use_rle := rle_payload * 10 < bitpack_payload * 7
        payload_bytes := rle_payload if use_rle else bitpack_payload
        total_bytes := CODEC_HDR_BYTES + pal_bytes + payload_bytes

        if total_bytes >= CODEC_HDR_BYTES + CHUNK_BYTES {
            return encode_raw_fallback(mem.slice_to_bytes(blocks), dst)
        }
        if total_bytes > len(dst) do return nil, false

            write_u16_le(dst[0:2], u16(pal_len))
            dst[2] = (bits | CODEC_FLAG_SPLIT_RLE) if use_rle else bits

            off := CODEC_HDR_BYTES
            mem.copy(&dst[off], &sc.palette[0], pal_bytes)
            off += pal_bytes

            if use_rle {
                write_u32_le(dst[off : off + 4], u32(run_count))
                off += 4
                mem.copy(&dst[off], &sc.rle_counts[0], run_count)
                off += run_count
                written := pack_u16_bits(sc.rle_vals[:run_count], bits, dst[off:])
                off += written
            } else {
                written := pack_u16_bits(sc.indices[:], bits, dst[off:])
                off += written
            }

            return dst[:off], true
}

chunk_encode :: proc(
    hdr: ^Chunk_Header,
    dst: []u8,
    scratch: ^Chunk_Codec_Scratch = nil,
) -> (encoded: []u8, ok: bool) {
    if hdr == nil || hdr.tiles == nil do return nil, false
    return chunk_encode_blocks(mem.slice_ptr((^u16)(hdr.tiles), CHUNK_BLOCK_COUNT), dst, scratch)
}

// Декодирование в срез блоков без дополнительных аллокаций
chunk_decode_blocks :: proc(src: []u8, blocks: []u16) -> bool {
    if len(blocks) != CHUNK_BLOCK_COUNT || len(src) < CODEC_HDR_BYTES do return false

        pal_len := int(read_u16_le(src[0:2]))
        mode_byte := src[2]

        // Raw fallback
        if pal_len == 0 && mode_byte == 16 {
            if len(src) < CODEC_HDR_BYTES + CHUNK_BYTES do return false
                mem.copy(raw_data(blocks), &src[CODEC_HDR_BYTES], CHUNK_BYTES)
                return true
        }

        if pal_len <= 0 || pal_len > CODEC_MAX_PALETTE do return false
            pal_bytes := pal_len * size_of(u16)
            off := CODEC_HDR_BYTES + pal_bytes
            if len(src) < off do return false

                palette: [CODEC_MAX_PALETTE]u16 // 8 KiB — безопасно для стека
                mem.copy(&palette[0], &src[CODEC_HDR_BYTES], pal_bytes)

                bits := mode_byte & CODEC_BITS_MASK

                // Однородный чанк
                if bits == 0 {
                    if pal_len != 1 do return false
                        b := palette[0]
                        for i in 0 ..< CHUNK_BLOCK_COUNT do blocks[i] = b
                            return true
                }
                if bits > 12 do return false

                    is_rle := (mode_byte & CODEC_FLAG_SPLIT_RLE) != 0
                    b_u := uint(bits)
                    mask := (u64(1) << b_u) - 1

                    if is_rle {
                        if len(src) < off + size_of(u32) do return false
                            run_count := int(read_u32_le(src[off : off + 4]))
                            off += size_of(u32)
                            if run_count <= 0 || run_count > CHUNK_BLOCK_COUNT do return false
                                if len(src) < off + run_count do return false
                                    counts := src[off : off + run_count]
                                    off += run_count

                                    packed_bytes := (run_count * int(bits) + 7) / 8
                                    if len(src) < off + packed_bytes do return false
                                        packed := src[off : off + packed_bytes]

                                        acc: u64 = 0
                                        avail: uint = 0
                                        in_pos := 0
                                        block_pos := 0

                                        for r in 0 ..< run_count {
                                            cnt := int(counts[r]) + 1
                                            if block_pos + cnt > CHUNK_BLOCK_COUNT do return false
                                                for avail < b_u {
                                                    acc |= u64(packed[in_pos]) << avail
                                                    in_pos += 1
                                                    avail += 8
                                                }
                                                idx := int(acc & mask)
                                                acc >>= b_u
                                                avail -= b_u
                                                if idx >= pal_len do return false
                                                    val := palette[idx]
                                                    for j in 0 ..< cnt {
                                                        blocks[block_pos + j] = val
                                                    }
                                                    block_pos += cnt
                                        }
                                        return block_pos == CHUNK_BLOCK_COUNT
                    }

                    // Режим 0: BitPack
                    packed_bytes := (CHUNK_BLOCK_COUNT * int(bits) + 7) / 8
                    if len(src) < off + packed_bytes do return false
                        packed := src[off : off + packed_bytes]

                        acc: u64 = 0
                        avail: uint = 0
                        in_pos := 0

                        for i in 0 ..< CHUNK_BLOCK_COUNT {
                            for avail < b_u {
                                acc |= u64(packed[in_pos]) << avail
                                in_pos += 1
                                avail += 8
                            }
                            idx := int(acc & mask)
                            acc >>= b_u
                            avail -= b_u
                            if idx >= pal_len do return false
                                blocks[i] = palette[idx]
                        }
                        return true
}

// Декодирование в hdr.tiles без дополнительных аллокаций
chunk_decode :: proc(src: []u8, hdr: ^Chunk_Header) -> bool {
    if hdr == nil || hdr.tiles == nil do return false
    return chunk_decode_blocks(src, mem.slice_ptr((^u16)(hdr.tiles), CHUNK_BLOCK_COUNT))
}
