package auth

import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/chacha20poly1305"
import "core:crypto/ed25519"
import "core:crypto/hkdf"
import "core:crypto/x25519"
import "core:mem"

AUTH_DOMAIN_SRV :: "lundragenion-srv-v1"
AUTH_DOMAIN_CLI :: "lundragenion-cli-v1"
AUTH_DOMAIN_KDF :: "lundragenion-kdf-v1"
AUTH_DOMAIN_KEY :: "lundragenion-sess-v1"

AUTH_MAX_NICK_LEN   :: 24
AUTH_MIN_NICK_LEN   :: 2
AUTH_PUB_HEX_LEN    :: ed25519.PUBLIC_KEY_SIZE * 2
AUTH_SEQ_SIZE       :: size_of(u64)
AUTH_AEAD_OVERHEAD  :: AUTH_SEQ_SIZE + chacha20poly1305.TAG_SIZE // 24 байта
AUTH_MAX_CHANNELS   :: 32
AUTH_REPLAY_WORDS   :: 4
AUTH_REPLAY_WINDOW  :: AUTH_REPLAY_WORDS * 64

Msg_Client_Hello :: struct #packed {
    protocol_version: u32,
    protocol_hash:    [32]u8,
    client_eph_pub:   [x25519.POINT_SIZE]u8,
    client_nonce:     [16]u8,
} // 84 байта

Msg_Server_Challenge :: struct #packed {
    server_eph_pub: [x25519.POINT_SIZE]u8,
    server_nonce:   [32]u8,
    server_pub:     [ed25519.PUBLIC_KEY_SIZE]u8,
    server_sig:     [ed25519.SIGNATURE_SIZE]u8,
} // 160 байт

Msg_Client_Auth :: struct #packed {
    player_pub: [ed25519.PUBLIC_KEY_SIZE]u8,
    client_sig: [ed25519.SIGNATURE_SIZE]u8,
    nick_len:   u8,
    nickname:   [AUTH_MAX_NICK_LEN]u8,
} // 121 байт

MSG_CLIENT_AUTH_WIRE_SIZE :: size_of(Msg_Client_Auth) + chacha20poly1305.TAG_SIZE // 137 байт

Client_Auth_Status :: enum u8 {
    Ok = 0,
    Bad_Handshake_State,
    Bad_Nickname,
    Server_Key_Mismatch,
    Bad_Server_Signature,
    Bad_Ephemeral_Key,
    Kdf_Failed,
}

Client_Handshake :: struct {
    protocol_version: u32,
    protocol_hash:    [32]u8,
    client_eph_priv:  [x25519.SCALAR_SIZE]u8,
    client_eph_pub:   [x25519.POINT_SIZE]u8,
    client_nonce:     [16]u8,
    valid:            bool,
}

Recv_Replay_Window :: struct {
    max_seq: u64,
    bitmap:  [AUTH_REPLAY_WORDS]u64,
}

Session_Cipher :: struct {
    send_ctx:     chacha20poly1305.Context,
    recv_ctx:     chacha20poly1305.Context,
    send_seq:     u64,
    recv_windows: [AUTH_MAX_CHANNELS]Recv_Replay_Window,
    active:       bool,
}

// =============================================================================
// ВНУТРЕННИЕ ХЕЛПЕРЫ
// =============================================================================

@(private = "file")
is_all_zero :: proc "contextless" (b: []u8) -> bool {
    acc: u8 = 0
    for v in b do acc |= v
    return acc == 0
}

@(private = "file")
write_u64_le :: #force_inline proc "contextless" (dst: []u8, v: u64) {
    for i in 0 ..< 8 do dst[i] = u8(v >> u64(i * 8))
}

@(private = "file")
read_u64_le :: #force_inline proc "contextless" (src: []u8) -> u64 {
    v: u64 = 0
    for i in 0 ..< 8 do v |= u64(src[i]) << u64(i * 8)
    return v
}

@(private = "file")
write_u32_le :: #force_inline proc "contextless" (dst: []u8, v: u32) {
    for i in 0 ..< 4 do dst[i] = u8(v >> u32(i * 8))
}

@(private = "file")
make_seq_iv :: #force_inline proc "contextless" (seq: u64) -> [chacha20poly1305.IV_SIZE]u8 {
    iv: [chacha20poly1305.IV_SIZE]u8
    write_u64_le(iv[:8], seq)
    return iv
}

@(private = "file")
is_valid_nick_bytes :: proc "contextless" (nick: []u8) -> bool {
    if len(nick) < AUTH_MIN_NICK_LEN || len(nick) > AUTH_MAX_NICK_LEN do return false
    for c in nick {
        ok := (c >= 'a' && c <= 'z') ||
        (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') ||
        c == '_' || c == '-'
        if !ok do return false
    }
    return true
}

@(private = "file")
copy_lower_ascii :: proc "contextless" (dst, src: []u8) -> int {
    n := min(len(dst), len(src))
    for i in 0 ..< n {
        c := src[i]
        if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
        dst[i] = c
    }
    return n
}

@(private = "file")
build_srv_transcript :: proc "contextless" (
protocol_version: u32,
protocol_hash: []u8,
cli_eph, cli_nonce, srv_eph, srv_nonce: []u8,
buf: []u8,
) -> []u8 {
    pos := 0
    dom := transmute([]u8)string(AUTH_DOMAIN_SRV)
    copy(buf[pos:], dom); pos += len(dom)
    write_u32_le(buf[pos : pos + 4], protocol_version); pos += 4
    copy(buf[pos:], protocol_hash); pos += len(protocol_hash)
    copy(buf[pos:], cli_eph);       pos += len(cli_eph)
    copy(buf[pos:], cli_nonce);     pos += len(cli_nonce)
    copy(buf[pos:], srv_eph);       pos += len(srv_eph)
    copy(buf[pos:], srv_nonce);     pos += len(srv_nonce)
    return buf[:pos]
}

@(private = "file")
build_cli_transcript :: proc "contextless" (
srv_nonce, srv_eph, cli_eph, srv_pub, nick_lower: []u8,
buf: []u8,
) -> []u8 {
    pos := 0
    dom := transmute([]u8)string(AUTH_DOMAIN_CLI)
    copy(buf[pos:], dom); pos += len(dom)
    copy(buf[pos:], srv_nonce);  pos += len(srv_nonce)
    copy(buf[pos:], srv_eph);    pos += len(srv_eph)
    copy(buf[pos:], cli_eph);    pos += len(cli_eph)
    copy(buf[pos:], srv_pub);    pos += len(srv_pub)
    copy(buf[pos:], nick_lower); pos += len(nick_lower)
    return buf[:pos]
}

// =============================================================================
// ШАГИ ХЭНДШЕЙКА НА КЛИЕНТЕ
// =============================================================================

client_begin_hello :: proc(protocol_version: u32, protocol_hash: [32]u8) -> (hello: Msg_Client_Hello, hs: Client_Handshake) {
    hs.protocol_version = protocol_version
    hs.protocol_hash    = protocol_hash
    crypto.rand_bytes(hs.client_eph_priv[:])
    crypto.rand_bytes(hs.client_nonce[:])
    x25519.scalarmult_basepoint(hs.client_eph_pub[:], hs.client_eph_priv[:])
    hs.valid = true

    hello = Msg_Client_Hello{
        protocol_version = protocol_version,
        protocol_hash    = protocol_hash,
        client_eph_pub   = hs.client_eph_pub,
        client_nonce     = hs.client_nonce,
    }
    return hello, hs
}

client_process_challenge :: proc(
hs: ^Client_Handshake,
challenge: Msg_Server_Challenge,
nickname: string,
password: string,
expected_server_pub: ^[ed25519.PUBLIC_KEY_SIZE]u8 = nil,
kdf_params := argon2id.PARAMS_OWASP_SMALL,
allocator := context.allocator,
) -> (
sealed_auth: [MSG_CLIENT_AUTH_WIRE_SIZE]u8,
sess: Session_Cipher,
server_pub: [ed25519.PUBLIC_KEY_SIZE]u8,
status: Client_Auth_Status,
) {
    if hs == nil || !hs.valid do return {}, {}, {}, .Bad_Handshake_State
    defer crypto.zero_explicit(hs, size_of(Client_Handshake))

    ch := challenge
    nick_bytes := transmute([]u8)nickname
    if !is_valid_nick_bytes(nick_bytes) do return {}, {}, {}, .Bad_Nickname

    if expected_server_pub != nil {
        if crypto.compare_constant_time(ch.server_pub[:], expected_server_pub[:]) != 1 {
            return {}, {}, {}, .Server_Key_Mismatch
        }
    }

    srv_pub_key: ed25519.Public_Key
    if !ed25519.public_key_set_bytes(&srv_pub_key, ch.server_pub[:]) {
        return {}, {}, {}, .Bad_Server_Signature
    }

    srv_tbuf: [256]u8
    srv_msg := build_srv_transcript(
    hs.protocol_version,
    hs.protocol_hash[:],
    hs.client_eph_pub[:], hs.client_nonce[:],
    ch.server_eph_pub[:], ch.server_nonce[:],
    srv_tbuf[:],
    )
    if !ed25519.verify(&srv_pub_key, srv_msg, ch.server_sig[:]) {
        return {}, {}, {}, .Bad_Server_Signature
    }

    if is_all_zero(ch.server_eph_pub[:]) do return {}, {}, {}, .Bad_Ephemeral_Key
    shared: [x25519.POINT_SIZE]u8
    defer crypto.zero_explicit(&shared, size_of(shared))
    x25519.scalarmult(shared[:], hs.client_eph_priv[:], ch.server_eph_pub[:])
    if is_all_zero(shared[:]) do return {}, {}, {}, .Bad_Ephemeral_Key

    salt_hkdf: [48]u8
    copy(salt_hkdf[:16], hs.client_nonce[:])
    copy(salt_hkdf[16:], ch.server_nonce[:])

    okm: [chacha20poly1305.KEY_SIZE * 2]u8
    defer crypto.zero_explicit(&okm, size_of(okm))
    hkdf.extract_and_expand(.SHA256, salt_hkdf[:], shared[:], transmute([]u8)string(AUTH_DOMAIN_KEY), okm[:])

    lower_nick: [AUTH_MAX_NICK_LEN]u8
    nlen := copy_lower_ascii(lower_nick[:], nick_bytes)

    kdf_salt_buf: [128]u8
    kdf_dom := transmute([]u8)string(AUTH_DOMAIN_KDF)
    sp := 0
    copy(kdf_salt_buf[sp:], kdf_dom);        sp += len(kdf_dom)
    copy(kdf_salt_buf[sp:], ch.server_pub[:]); sp += len(ch.server_pub)
    copy(kdf_salt_buf[sp:], lower_nick[:nlen]); sp += nlen

    seed: [ed25519.PRIVATE_KEY_SIZE]u8
    defer crypto.zero_explicit(&seed, size_of(seed))

    params := kdf_params
    if err := argon2id.derive(&params, transmute([]u8)password, kdf_salt_buf[:sp], seed[:], allocator = allocator); err != .None {
        return {}, {}, {}, .Kdf_Failed
    }

    player_priv: ed25519.Private_Key
    defer crypto.zero_explicit(&player_priv, size_of(player_priv))
    if !ed25519.private_key_set_bytes(&player_priv, seed[:]) {
        return {}, {}, {}, .Kdf_Failed
    }

    player_pub_obj: ed25519.Public_Key
    ed25519.public_key_set_priv(&player_pub_obj, &player_priv)

    auth_msg: Msg_Client_Auth
    defer crypto.zero_explicit(&auth_msg, size_of(auth_msg))
    ed25519.public_key_bytes(&player_pub_obj, auth_msg.player_pub[:])
    auth_msg.nick_len = u8(nlen)
    copy(auth_msg.nickname[:nlen], nick_bytes[:nlen])

    cli_tbuf: [256]u8
    cli_msg := build_cli_transcript(
    ch.server_nonce[:], ch.server_eph_pub[:],
    hs.client_eph_pub[:], ch.server_pub[:],
    lower_nick[:nlen], cli_tbuf[:],
    )
    ed25519.sign(&player_priv, cli_msg, auth_msg.client_sig[:])

    send_ctx: chacha20poly1305.Context
    chacha20poly1305.init(&send_ctx, okm[:32])

    plain: [size_of(Msg_Client_Auth)]u8
    defer crypto.zero_explicit(&plain, size_of(plain))
    mem.copy(raw_data(plain[:]), &auth_msg, size_of(Msg_Client_Auth))

    iv0 := make_seq_iv(0)
    aad := ch.server_nonce[:]
    ct  := sealed_auth[:size_of(Msg_Client_Auth)]
    tag := sealed_auth[size_of(Msg_Client_Auth):]
    chacha20poly1305.seal(&send_ctx, ct, tag, iv0[:], aad, plain[:])

    sess = Session_Cipher{
        send_ctx = send_ctx,
        send_seq = 1,
        active   = true,
    }
    chacha20poly1305.init(&sess.recv_ctx, okm[32:])

    return sealed_auth, sess, ch.server_pub, .Ok
}

// =============================================================================
// ШИФРОВАНИЕ / РАСШИФРОВКА ТРАФИКА СЕССИИ (поканальное 256-битное окно)
// =============================================================================

@(private = "file")
shift_bitmap_left_256 :: proc "contextless" (bm: ^[AUTH_REPLAY_WORDS]u64, shift: u64) {
    if shift >= AUTH_REPLAY_WINDOW {
        bm^ = {}
        return
    }
    word_shift := int(shift >> 6)
    bit_shift  := u64(shift & 63)
    for i := AUTH_REPLAY_WORDS - 1; i >= 0; i -= 1 {
        src := i - word_shift
        if src < 0 {
            bm[i] = 0
        } else {
            val := bm[src] << bit_shift
            if bit_shift > 0 && src - 1 >= 0 {
                val |= bm[src - 1] >> (64 - bit_shift)
            }
            bm[i] = val
        }
    }
}

@(private = "file")
replay_check :: proc "contextless" (w: ^Recv_Replay_Window, seq: u64) -> (is_ahead: bool, diff: u64, ok: bool) {
    if seq == 0 do return false, 0, false
    if seq > w.max_seq do return true, 0, true
    diff = w.max_seq - seq
    if diff >= AUTH_REPLAY_WINDOW do return false, 0, false
    if (w.bitmap[int(diff >> 6)] & (u64(1) << (diff & 63))) != 0 do return false, 0, false
    return false, diff, true
}

@(private = "file")
replay_commit :: proc "contextless" (w: ^Recv_Replay_Window, seq: u64, is_ahead: bool, diff: u64) {
    if is_ahead {
        shift_bitmap_left_256(&w.bitmap, seq - w.max_seq)
        w.bitmap[0] |= 1
        w.max_seq = seq
    } else {
        w.bitmap[int(diff >> 6)] |= u64(1) << (diff & 63)
    }
}

session_seal :: proc(sess: ^Session_Cipher, channel: u8, plaintext, out_buf: []u8) -> (packet: []u8, ok: bool) {
    if sess == nil || !sess.active do return nil, false
    need := len(plaintext) + AUTH_AEAD_OVERHEAD
    if len(out_buf) < need do return nil, false

    seq := sess.send_seq
    sess.send_seq += 1
    iv  := make_seq_iv(seq)
    aad := [1]u8{channel}

    write_u64_le(out_buf[:AUTH_SEQ_SIZE], seq)
    dst := out_buf[AUTH_SEQ_SIZE : AUTH_SEQ_SIZE + len(plaintext)]
    tag := out_buf[AUTH_SEQ_SIZE + len(plaintext) : need]
    chacha20poly1305.seal(&sess.send_ctx, dst, tag, iv[:], aad[:], plaintext)
    return out_buf[:need], true
}

session_open :: proc(sess: ^Session_Cipher, channel: u8, packet, out_plain: []u8) -> (plaintext: []u8, ok: bool) {
    if sess == nil || !sess.active || int(channel) >= AUTH_MAX_CHANNELS do return nil, false
    if len(packet) < AUTH_AEAD_OVERHEAD do return nil, false

    seq := read_u64_le(packet[:AUTH_SEQ_SIZE])
    w   := &sess.recv_windows[channel]
    is_ahead, diff, r_ok := replay_check(w, seq)
    if !r_ok do return nil, false

    plen := len(packet) - AUTH_AEAD_OVERHEAD
    if len(out_plain) < plen do return nil, false

    iv  := make_seq_iv(seq)
    aad := [1]u8{channel}
    ct  := packet[AUTH_SEQ_SIZE : AUTH_SEQ_SIZE + plen]
    tag := packet[AUTH_SEQ_SIZE + plen:]
    dst := out_plain[:plen]

    if !chacha20poly1305.open(&sess.recv_ctx, dst, iv[:], aad[:], ct, tag) {
        return nil, false
    }

    replay_commit(w, seq, is_ahead, diff)
    return dst, true
}

session_destroy :: proc(sess: ^Session_Cipher) {
    if sess == nil do return
    chacha20poly1305.reset(&sess.send_ctx)
    chacha20poly1305.reset(&sess.recv_ctx)
    crypto.zero_explicit(sess, size_of(Session_Cipher))
}