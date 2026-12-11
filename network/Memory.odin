package network

import "core:math/rand"
import "core:net"
import "core:slice"
import "core:time"

when ODIN_OS == .Linux {
    foreign import libc "system:c"

    foreign libc {
        setsockopt :: proc(sockfd: i32, level: i32, optname: i32, optval: rawptr, optlen: u32) -> i32 ---
        ioctl      :: proc(fd: i32, request: u64, #c_vararg args: ..any) -> i32 ---
    }
}

// ============================================================================
// [Memory :: Physical] — Выделение, реаллокация и zero-init safe очистка
// ============================================================================

mem_bytes_clone :: proc(raw: []byte) -> []byte {
    if len(raw) == 0 do return nil
    return slice.clone(raw)
}

mem_bytes_free :: proc(b: ^[]byte) {
    if b != nil && b^ != nil {
        delete(b^)
        b^ = nil
    }
}

mem_peer_init :: proc(peer: ^Peer_Transport) {
    if peer == nil do return
    peer.reassembly_map    = make(map[u32]Reassembly_Message)
    peer.sent_history      = make(map[u32]Sent_Packet)
    peer.pending_reliable  = make([dynamic]Sent_Fragment)
    peer.retry_counts      = make(map[u32]u8)
    peer.seen_msg_ids      = make(map[u32]i64)
    peer.stale_u32_scratch = make([dynamic]u32, 0, 64)
    peer.recv_msg_scratch  = make([dynamic]Message, 0, 32)
}

mem_peer_alloc_new :: proc() -> ^Peer_Transport {
    return new(Peer_Transport)
}

mem_peer_free_ptr :: proc(peer: ^Peer_Transport) {
    if peer == nil do return
    mem_peer_destroy(peer)
    free(peer)
}

mem_channel_alloc :: proc(config: Channel_Config, now_ms: i64) -> ^Channel_Queue {
    cq := new(Channel_Queue)
    cq.config         = config
    cq.key_to_slot    = make(map[Replace_Key]u32)
    cq.last_token_ms  = now_ms
    cq.tokens         = f32(config.bandwidth_budget_bps)
    cq.next_order_seq = 1
    return cq
}

mem_channel_alloc_reorder :: proc(rs: ^Channel_Recv_State) {
    if rs == nil do return
    rs.reorder_buffer = make(map[u32]Message)
}

mem_channel_destroy :: proc(cq: ^Channel_Queue) {
    if cq == nil do return
    for &e in cq.entries {
        if e.is_valid {
            delete(e.msg.payload)
            e.msg.payload = nil
            e.is_valid = false
        }
    }
    delete(cq.key_to_slot)
    free(cq)
}

mem_peer_destroy :: proc(peer: ^Peer_Transport) {
    if peer == nil do return
    for cq, i in peer.channels {
        if cq != nil {
            mem_channel_destroy(cq)
            peer.channels[i] = nil
        }
    }
    for &rs in peer.recv_channel_state {
        for _, msg in rs.reorder_buffer {
            delete(msg.payload)
        }
        delete(rs.reorder_buffer)
    }
    for _, re_msg in peer.reassembly_map {
        delete(re_msg.payload)
    }
    delete(peer.reassembly_map)

    for _, rec in peer.sent_history {
        for frag in rec.fragments {
            delete(frag.msg.payload)
        }
        delete(rec.fragments)
    }
    delete(peer.sent_history)

    for frag in peer.pending_reliable {
        delete(frag.msg.payload)
    }
    delete(peer.pending_reliable)

    delete(peer.retry_counts)
    delete(peer.seen_msg_ids)
    delete(peer.stale_u32_scratch)
    delete(peer.recv_msg_scratch)
    peer^ = {}
}

mem_channel_set_key_slot :: proc(cq: ^Channel_Queue, key: Replace_Key, slot: u32) {
    cq.key_to_slot[key] = slot
}

mem_reorder_put :: proc(rs: ^Channel_Recv_State, seq: u32, msg: Message) {
    rs.reorder_buffer[seq] = msg
}

mem_reorder_take :: proc(rs: ^Channel_Recv_State, seq: u32) -> (Message, bool) {
    msg, ok := rs.reorder_buffer[seq]
    if ok do delete_key(&rs.reorder_buffer, seq)
    return msg, ok
}

mem_sent_history_commit :: proc(peer: ^Peer_Transport, seq: u32, now_ms: i64, actually_sent: bool) {
    if len(peer.pending_reliable) == 0 do return
    peer.sent_history[seq] = Sent_Packet{
        seq           = seq,
        sent_at_ms    = now_ms,
        is_retransmit = !actually_sent,
        fragments     = peer.pending_reliable,
    }
    peer.pending_reliable = make([dynamic]Sent_Fragment)
}

mem_sent_history_take :: proc(peer: ^Peer_Transport, seq: u32) -> (Sent_Packet, bool) {
    rec, ok := peer.sent_history[seq]
    if ok do delete_key(&peer.sent_history, seq)
    return rec, ok
}

mem_sent_history_free_record :: proc(peer: ^Peer_Transport, seq: u32, rec: Sent_Packet) {
    for frag in rec.fragments {
        delete(frag.msg.payload)
        delete_key(&peer.retry_counts, frag.msg.id)
    }
    delete(rec.fragments)
    delete_key(&peer.sent_history, seq)
}

mem_sent_fragments_free :: proc(frags: ^[dynamic]Sent_Fragment) {
    if frags != nil {
        delete(frags^)
        frags^ = nil
    }
}

mem_pending_reliable_push :: proc(peer: ^Peer_Transport, frag: Sent_Fragment) {
    append(&peer.pending_reliable, frag)
}

mem_retry_set :: proc(peer: ^Peer_Transport, msg_id: u32, retries: u8) {
    peer.retry_counts[msg_id] = retries
}

mem_retry_remove :: proc(peer: ^Peer_Transport, msg_id: u32) {
    delete_key(&peer.retry_counts, msg_id)
}

mem_seen_put :: proc(peer: ^Peer_Transport, msg_id: u32, now_ms: i64) {
    peer.seen_msg_ids[msg_id] = now_ms
}

mem_seen_remove :: proc(peer: ^Peer_Transport, msg_id: u32) {
    delete_key(&peer.seen_msg_ids, msg_id)
}

mem_reassembly_get_or_alloc :: proc(
peer: ^Peer_Transport,
hdr: Fragment_Header,
now_ms: i64,
) -> ^Reassembly_Message {
    if re, exists := &peer.reassembly_map[hdr.msg_id]; exists {
        return re
    }
    peer.reassembly_map[hdr.msg_id] = Reassembly_Message{
        msg_id        = hdr.msg_id,
        channel_id    = hdr.channel_id,
        order_seq     = hdr.order_seq,
        total_frags   = hdr.frag_total,
        real_len      = -1,
        first_seen_ms = now_ms,
        payload       = make([dynamic]byte, int(hdr.frag_total) * FRAG_BODY_MAX),
    }
    return &peer.reassembly_map[hdr.msg_id]
}

mem_reassembly_remove :: proc(peer: ^Peer_Transport, msg_id: u32) {
    if re, exists := peer.reassembly_map[msg_id]; exists {
        delete(re.payload)
        delete_key(&peer.reassembly_map, msg_id)
    }
}

mem_u32_scratch_reset :: proc(peer: ^Peer_Transport) {
    clear(&peer.stale_u32_scratch)
}

mem_u32_scratch_push :: proc(peer: ^Peer_Transport, v: u32) {
    append(&peer.stale_u32_scratch, v)
}

mem_msg_list_reset :: proc(list: ^[dynamic]Message) {
    clear(list)
}

mem_msg_list_push :: proc(list: ^[dynamic]Message, msg: Message) {
    append(list, msg)
}

mem_config_clone :: proc(cfg: Net_Config) -> Net_Config {
    c := cfg
    if len(cfg.channels) > 0 {
        c.channels = slice.clone(cfg.channels)
    }
    return c
}

mem_config_free :: proc(cfg: ^Net_Config) {
    if cfg == nil do return
    delete(cfg.channels)
    cfg^ = {}
}

mem_client_init :: proc(c: ^Client, cfg: Net_Config) {
    c.cfg    = mem_config_clone(cfg)
    c.events = make([dynamic]Network_Event)
}

mem_client_destroy :: proc(c: ^Client) {
    if c == nil do return
    mem_peer_destroy(&c.peer)
    mem_config_free(&c.cfg)
    mem_events_destroy(&c.events)
    c^ = {}
}

mem_server_init :: proc(s: ^Server, cfg: Net_Config) {
    s.cfg          = mem_config_clone(cfg)
    s.peers        = make(map[net.Endpoint]^Peer_Transport)
    s.events       = make([dynamic]Network_Event)
    s.dead_scratch = make([dynamic]net.Endpoint)
}

mem_server_destroy :: proc(s: ^Server) {
    if s == nil do return
    for _, peer in s.peers {
        mem_peer_free_ptr(peer)
    }
    delete(s.peers)
    mem_events_destroy(&s.events)
    delete(s.dead_scratch)
    mem_config_free(&s.cfg)
    s^ = {}
}

mem_server_put_peer :: proc(s: ^Server, ep: net.Endpoint, peer: ^Peer_Transport) {
    s.peers[ep] = peer
}

mem_server_remove_peer :: proc(s: ^Server, ep: net.Endpoint) {
    if peer, ok := s.peers[ep]; ok {
        mem_peer_free_ptr(peer)
        delete_key(&s.peers, ep)
    }
}

mem_dead_reset :: proc(list: ^[dynamic]net.Endpoint) {
    clear(list)
}

mem_dead_push :: proc(list: ^[dynamic]net.Endpoint, ep: net.Endpoint) {
    append(list, ep)
}

mem_events_clear :: proc(events: ^[dynamic]Network_Event) {
    if events == nil do return
    for &ev in events^ {
        delete(ev.payload)
        ev.payload = nil
    }
    clear(events)
}

mem_events_destroy :: proc(events: ^[dynamic]Network_Event) {
    if events == nil do return
    mem_events_clear(events)
    delete(events^)
    events^ = nil
}

mem_events_push :: proc(events: ^[dynamic]Network_Event, ev: Network_Event) {
    append(events, ev)
}

inbox_clear :: proc(inbox: ^Inbox) {
    if inbox == nil do return
    mem_events_clear(&inbox.events)
}

inbox_destroy :: proc(inbox: ^Inbox) {
    if inbox == nil do return
    mem_events_destroy(&inbox.events)
}

mem_inbox_append_cloned :: proc(inbox: ^Inbox, src: []Network_Event) {
    for ev in src {
        copied := ev
        if len(ev.payload) > 0 {
            copied.payload = slice.clone(ev.payload)
        }
        append(&inbox.events, copied)
    }
}

outbox_clear :: proc(o: ^Outbox) {
    if o == nil do return
    for &it in o.items {
        delete(it.payload)
        it.payload = nil
    }
    clear(&o.items)
}

outbox_destroy :: proc(o: ^Outbox) {
    if o == nil do return
    outbox_clear(o)
    delete(o.items)
}

mem_outbox_push :: proc(o: ^Outbox, item: Outgoing) {
    append(&o.items, item)
}

// --- TCP память ---

mem_tcp_conn_alloc :: proc(sock: net.TCP_Socket, ep: net.Endpoint) -> ^TCP_Conn {
    conn := new(TCP_Conn)
    conn.socket   = sock
    conn.endpoint = ep
    return conn
}

mem_tcp_conn_free :: proc(conn: ^TCP_Conn) {
    if conn == nil do return
    res_tcp_close_socket(conn.socket)
    delete(conn.inbuf)
    delete(conn.outbuf)
    free(conn)
}

mem_tcp_inbuf_append :: proc(c: ^TCP_Conn, data: []byte) {
    append(&c.inbuf, ..data)
}

mem_tcp_inbuf_consume :: proc(c: ^TCP_Conn, n: int) {
    if n > 0 do remove_range(&c.inbuf, 0, n)
}

mem_tcp_outbuf_consume :: proc(c: ^TCP_Conn, n: int) {
    if n > 0 do remove_range(&c.outbuf, 0, n)
}

mem_tcp_outbuf_push_frame :: proc(c: ^TCP_Conn, raw: []byte) -> bool {
    if len(raw) == 0 || len(raw) > TCP_MAX_FRAME do return false
    n := u32(len(raw))
    append(&c.outbuf, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24))
    append(&c.outbuf, ..raw)
    return true
}

mem_tcp_client_init :: proc(c: ^TCP_Client, conn: ^TCP_Conn) {
    c.conn   = conn
    c.events = make([dynamic]Network_Event)
}

mem_tcp_client_destroy :: proc(c: ^TCP_Client) {
    if c == nil do return
    mem_tcp_conn_free(c.conn)
    mem_events_destroy(&c.events)
    c^ = {}
}

mem_tcp_server_init :: proc(s: ^TCP_Server) {
    s.conns        = make(map[net.Endpoint]^TCP_Conn)
    s.events       = make([dynamic]Network_Event)
    s.dead_scratch = make([dynamic]net.Endpoint)
}

mem_tcp_server_destroy :: proc(s: ^TCP_Server) {
    if s == nil do return
    for _, conn in s.conns do mem_tcp_conn_free(conn)
    delete(s.conns)
    mem_events_destroy(&s.events)
    delete(s.dead_scratch)
    s^ = {}
}

mem_tcp_server_put_conn :: proc(s: ^TCP_Server, ep: net.Endpoint, conn: ^TCP_Conn) {
    s.conns[ep] = conn
}

mem_tcp_server_remove_conn :: proc(s: ^TCP_Server, ep: net.Endpoint) {
    if conn, ok := s.conns[ep]; ok {
        mem_tcp_conn_free(conn)
        delete_key(&s.conns, ep)
    }
}

// ============================================================================
// [Memory :: Resources] — Сокеты ОС, системные часы и генератор случайных чисел
// ============================================================================

res_now_ms :: proc() -> i64 {
    return time.to_unix_nanoseconds(time.now()) / 1_000_000
}

res_sleep_ms :: proc(ms: i64) {
    if ms > 0 do time.sleep(time.Duration(ms) * time.Millisecond)
}

res_rand_percent :: proc() -> f32 {
    return rand.float32_range(0.0, 100.0)
}

res_set_socket_buffers :: proc(socket: net.UDP_Socket, size_bytes: i32 = 4 * 1024 * 1024) {
    when ODIN_OS == .Linux {
        raw_fd := i32(transmute(u64)socket)
        buf_size := size_bytes
        setsockopt(raw_fd, SOL_SOCKET, SO_RCVBUF, &buf_size, u32(size_of(buf_size)))
        setsockopt(raw_fd, SOL_SOCKET, SO_SNDBUF, &buf_size, u32(size_of(buf_size)))
    }
}

res_get_kernel_send_queue_bytes :: proc(socket: net.UDP_Socket) -> int {
    when ODIN_OS == .Linux {
        raw_fd := i32(transmute(u64)socket)
        pending_bytes: i32
        if ioctl(raw_fd, SIOCOUTQ, &pending_bytes) == 0 {
            return int(pending_bytes)
        }
    }
    return 0
}

res_udp_open_client :: proc(ip: string, port: int, buf_bytes: i32) -> (sock: net.UDP_Socket, target: net.Endpoint, ok: bool) {
    addr, addr_ok := net.parse_ip4_address(ip)
    if !addr_ok do return {}, {}, false
    target = net.Endpoint{address = addr, port = port}

    any_sock, err := net.create_socket(.IP4, .UDP)
    if err != nil do return {}, {}, false
    sock = any_sock.(net.UDP_Socket)
    net.set_blocking(sock, false)
    res_set_socket_buffers(sock, buf_bytes != 0 ? buf_bytes : 4 * 1024 * 1024)
    return sock, target, true
}

res_udp_open_server :: proc(port: int, buf_bytes: i32) -> (sock: net.UDP_Socket, ok: bool) {
    any_sock, err := net.create_socket(.IP4, .UDP)
    if err != nil do return {}, false
    if net.bind(any_sock, net.Endpoint{address = net.IP4_Any, port = port}) != nil {
        net.close(any_sock)
        return {}, false
    }
    sock = any_sock.(net.UDP_Socket)
    net.set_blocking(sock, false)
    res_set_socket_buffers(sock, buf_bytes != 0 ? buf_bytes : 4 * 1024 * 1024)
    return sock, true
}

res_udp_close :: proc(sock: net.UDP_Socket) {
    net.close(sock)
}

res_udp_send :: proc(sock: net.UDP_Socket, data: []byte, target: net.Endpoint) -> (int, bool) {
    n, err := net.send_udp(sock, data, target)
    return n, err == nil && n > 0
}

res_udp_recv :: proc(sock: net.UDP_Socket, buf: []byte) -> (n: int, remote: net.Endpoint, ok: bool) {
    bytes_read, src, err := net.recv_udp(sock, buf)
    if err != nil || bytes_read <= 0 do return 0, {}, false
    return bytes_read, src, true
}

res_tcp_connect :: proc(ip: string, port: int) -> (sock: net.TCP_Socket, ep: net.Endpoint, ok: bool) {
    addr, addr_ok := net.parse_ip4_address(ip)
    if !addr_ok do return {}, {}, false
    ep = net.Endpoint{address = addr, port = port}
    s, err := net.dial_tcp_from_endpoint(ep)
    if err != nil do return {}, {}, false
    if net.set_blocking(s, false) != nil {
        net.close(s)
        return {}, {}, false
    }
    return s, ep, true
}

res_tcp_listen :: proc(port: int) -> (sock: net.TCP_Socket, ok: bool) {
    s, err := net.listen_tcp(net.Endpoint{address = net.IP4_Any, port = port})
    if err != nil do return {}, false
    if net.set_blocking(s, false) != nil {
        net.close(s)
        return {}, false
    }
    return s, true
}

res_tcp_accept :: proc(listener: net.TCP_Socket) -> (client: net.TCP_Socket, src: net.Endpoint, ok: bool) {
    c, ep, err := net.accept_tcp(listener)
    if err != nil do return {}, {}, false
    if net.set_blocking(c, false) != nil {
        net.close(c)
        return {}, {}, false
    }
    return c, ep, true
}

res_tcp_close_socket :: proc(sock: net.TCP_Socket) {
    net.close(sock)
}

res_tcp_send :: proc(sock: net.TCP_Socket, data: []byte) -> (n: int, err: net.TCP_Send_Error) {
    return net.send_tcp(sock, data)
}

res_tcp_recv :: proc(sock: net.TCP_Socket, buf: []byte) -> (n: int, err: net.TCP_Recv_Error) {
    return net.recv_tcp(sock, buf)
}