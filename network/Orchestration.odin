package network

import "core:net"
import "core:sync"

// ============================================================================
// 1. ТРАНСПОРТ (Peer_Transport & Channel_Queue)
// ============================================================================

peer_init :: proc(peer: ^Peer_Transport, params := Transport_Params{}) {
    mem_peer_init(peer)
    peer.params        = resolve_transport_params(params)
    peer.next_msg_id   = 1
    peer.local_seq     = 1
    peer.remote_seq    = 0
    peer.recv_ack_mask = 0
    peer.last_recv_ms  = res_now_ms()
    peer.last_send_ms  = 0
}

peer_destroy :: proc(peer: ^Peer_Transport) {
    mem_peer_destroy(peer)
}

channel_create :: proc(peer: ^Peer_Transport, config: Channel_Config) -> ^Channel_Queue {
    cq := mem_channel_alloc(config, res_now_ms())
    peer.channels[config.id] = cq

    if config.ordered {
        peer.recv_channel_state[config.id].next_expected_order = 1
        mem_channel_alloc_reorder(&peer.recv_channel_state[config.id])
    }
    return cq
}

peer_setup :: proc(peer: ^Peer_Transport, cfg: Net_Config) {
    peer_init(peer, cfg.transport)
    peer.chaos = cfg.chaos

    defaults := DEFAULT_CHANNELS
    channels := cfg.channels if len(cfg.channels) > 0 else defaults[:]
    for ch in channels do channel_create(peer, ch)
}

peer_stats :: proc(peer: ^Peer_Transport) -> Peer_Stats {
    return op_peer_stats(peer, res_now_ms())
}

channel_push :: proc(cq: ^Channel_Queue, msg: Message) -> bool {
    cq.pushed_count += 1
    m := msg

    if cq.config.ordered && m.order_seq == 0 {
        m.order_seq = cq.next_order_seq
        cq.next_order_seq += 1
    }

    if m.policy == .Replace_By_Key && m.replace_key != 0 {
        if slot, exists := cq.key_to_slot[m.replace_key]; exists {
            if cq.entries[slot].is_valid &&
            cq.entries[slot].msg.policy == .Replace_By_Key &&
            cq.entries[slot].msg.replace_key == m.replace_key {
                if m.id >= cq.entries[slot].msg.id {
                    mem_bytes_free(&cq.entries[slot].msg.payload)
                    cq.entries[slot].msg = m
                    cq.replaced_count += 1
                } else {
                    mem_bytes_free(&m.payload)
                }
                return true
            }
        }
    }

    head := sync.atomic_load(&cq.head)
    tail := sync.atomic_load(&cq.tail)

    if (head - tail) >= QUEUE_CAP {
        old_slot := tail & (QUEUE_CAP - 1)
        if cq.entries[old_slot].is_valid {
            mem_bytes_free(&cq.entries[old_slot].msg.payload)
            cq.entries[old_slot].is_valid = false
        }
        sync.atomic_store(&cq.tail, tail + 1)
    }

    current_head := sync.atomic_load(&cq.head)
    slot := current_head & (QUEUE_CAP - 1)
    cq.entries[slot] = Queue_Entry{msg = m, is_valid = true}

    if m.policy == .Replace_By_Key {
        mem_channel_set_key_slot(cq, m.replace_key, slot)
    }

    sync.atomic_store(&cq.head, current_head + 1)
    return true
}

send_raw :: proc(peer: ^Peer_Transport, channel_id: u8, raw: []byte, opts := Send_Options{}) -> bool {
    owned := mem_bytes_clone(raw)
    if !send_raw_owned(peer, channel_id, owned, opts) {
        mem_bytes_free(&owned)
        return false
    }
    return true
}

send_raw_owned :: proc(peer: ^Peer_Transport, channel_id: u8, payload: []byte, opts := Send_Options{}) -> bool {
    if peer == nil || int(channel_id) >= MAX_CHANNELS do return false
    cq := peer.channels[channel_id]
    if cq == nil do return false

    if !op_can_accept_message(cq, len(payload), opts) {
        if len(payload) > MAX_MESSAGE_SIZE ||
        (cq.config.bandwidth_budget_bps != 0 && f32(len(payload)) > 2.0 * f32(cq.config.bandwidth_budget_bps)) {
            cq.dropped_oversized += 1
        }
        return false
    }

    msg := Message{
        id         = op_next_msg_id(peer),
        channel_id = channel_id,
        payload    = payload,
        policy     = .Never,
    }
    if opts.ttl_ms > 0 {
        msg.policy    = .Timeout
        msg.expire_at = res_now_ms() + opts.ttl_ms
    }
    if opts.replace_key != 0 {
        msg.policy      = .Replace_By_Key
        msg.replace_key = opts.replace_key
    }
    return channel_push(cq, msg)
}

// --- Подтверждения, ретраи, очистка ---

@(private = "file")
mark_seq_acked :: proc(peer: ^Peer_Transport, seq: u32, now_ms: i64) {
    rec, exists := peer.sent_history[seq]
    if !exists do return
    if !rec.is_retransmit {
        sample := f32(now_ms - rec.sent_at_ms)
        if sample >= 0 do update_rtt_estimate(peer, max(sample, 1.0))
    }
    mem_sent_history_free_record(peer, seq, rec)
}

@(private = "file")
process_incoming_acks :: proc(peer: ^Peer_Transport, ack_seq: u32, ack_bitfield: u64, now_ms: i64) {
    mark_seq_acked(peer, ack_seq, now_ms)
    for i in u32(0) ..< 64 {
        if (ack_bitfield & (u64(1) << i)) != 0 && ack_seq > i {
            mark_seq_acked(peer, ack_seq - i, now_ms)
        }
    }
}

check_retransmits :: proc(peer: ^Peer_Transport, now_ms: i64) {
    base_rto := current_rto_ms(peer)
    mem_u32_scratch_reset(peer)

    for seq, rec in peer.sent_history {
        max_retries: u8 = 0
        for frag in rec.fragments {
            r := peer.retry_counts[frag.msg.id]
            if r > max_retries do max_retries = r
        }
        shift := min(max_retries, peer.params.max_backoff_shift)
        if now_ms - rec.sent_at_ms >= base_rto * i64(1 << shift) {
            mem_u32_scratch_push(peer, seq)
        }
    }

    for seq in peer.stale_u32_scratch {
        rec, ok := mem_sent_history_take(peer, seq)
        if !ok do continue
        frags := rec.fragments
        for &frag in frags {
            retries := peer.retry_counts[frag.msg.id]
            if retries >= peer.params.max_retries {
                peer.messages_dropped_retries += 1
                mem_bytes_free(&frag.msg.payload)
                mem_retry_remove(peer, frag.msg.id)
                continue
            }
            mem_retry_set(peer, frag.msg.id, retries + 1)
            peer.retransmit_count += 1
            if cq := peer.channels[frag.channel_id]; cq != nil {
                channel_push(cq, frag.msg)
            } else {
                mem_bytes_free(&frag.msg.payload)
            }
        }
        mem_sent_fragments_free(&frags)
    }
}

reassembly_cleanup :: proc(peer: ^Peer_Transport, now_ms: i64) {
    mem_u32_scratch_reset(peer)
    for msg_id, re_msg in peer.reassembly_map {
        if now_ms - re_msg.first_seen_ms > peer.params.reassembly_timeout_ms {
            mem_u32_scratch_push(peer, msg_id)
        }
    }
    for msg_id in peer.stale_u32_scratch {
        mem_reassembly_remove(peer, msg_id)
    }
}

cleanup_seen_msg_ids :: proc(peer: ^Peer_Transport, now_ms: i64) {
    mem_u32_scratch_reset(peer)
    for msg_id, seen_at in peer.seen_msg_ids {
        if now_ms - seen_at > peer.params.seen_msg_id_ttl_ms {
            mem_u32_scratch_push(peer, msg_id)
        }
    }
    for msg_id in peer.stale_u32_scratch {
        mem_seen_remove(peer, msg_id)
    }
}

// --- Доставка и упорядочивание ---

@(private = "file")
skip_ordered_gap :: proc(rs: ^Channel_Recv_State, received: ^[dynamic]Message, now_ms: i64) {
    min_seq, have_min := op_find_min_reorder_seq(rs)
    if !have_min {
        rs.gap_started_ms = 0
        return
    }
    rs.next_expected_order = min_seq

    for {
        buffered, ok := mem_reorder_take(rs, rs.next_expected_order)
        if !ok do break
        mem_msg_list_push(received, buffered)
        rs.next_expected_order += 1
    }
    rs.gap_started_ms = now_ms if len(rs.reorder_buffer) > 0 else 0
}

@(private = "file")
release_ordered :: proc(peer: ^Peer_Transport, cq: ^Channel_Queue, msg: Message, received: ^[dynamic]Message, now_ms: i64) {
    rs := &peer.recv_channel_state[cq.config.id]
    if rs.next_expected_order == 0 do rs.next_expected_order = 1

    if msg.order_seq == rs.next_expected_order {
        mem_msg_list_push(received, msg)
        rs.next_expected_order += 1
        rs.gap_started_ms = 0
        for {
            buffered, ok := mem_reorder_take(rs, rs.next_expected_order)
            if !ok do break
            mem_msg_list_push(received, buffered)
            rs.next_expected_order += 1
        }
        if len(rs.reorder_buffer) > 0 do rs.gap_started_ms = now_ms
        return
    }
    if msg.order_seq > rs.next_expected_order {
        mem_reorder_put(rs, msg.order_seq, msg)
        if rs.gap_started_ms == 0 do rs.gap_started_ms = now_ms
    } else {
        m := msg
        mem_bytes_free(&m.payload)
        return
    }
    if rs.gap_started_ms != 0 && now_ms - rs.gap_started_ms > peer.params.ordered_gap_timeout_ms {
        skip_ordered_gap(rs, received, now_ms)
    }
}

@(private = "file")
deliver_message :: proc(peer: ^Peer_Transport, msg: Message, received: ^[dynamic]Message, now_ms: i64) {
    m := msg
    cq := peer.channels[m.channel_id]
    if cq != nil && cq.config.reliable {
        if _, seen := peer.seen_msg_ids[m.id]; seen {
            mem_bytes_free(&m.payload)
            return
        }
        mem_seen_put(peer, m.id, now_ms)
    }
    if cq != nil && cq.config.ordered {
        release_ordered(peer, cq, m, received, now_ms)
    } else {
        mem_msg_list_push(received, m)
    }
}

// --- Отправка датаграмм и приём ---

flush_send_buffer :: proc(peer: ^Peer_Transport, socket: net.UDP_Socket, target: net.Endpoint, now_ms: i64) -> bool {
    if peer.send_offset < size_of(Datagram_Header) do return true

    if res_get_kernel_send_queue_bytes(socket) > peer.params.kernel_high_watermark {
        peer.backpressure_events += 1
        return false
    }

    if peer.chaos.enabled {
        if res_rand_percent() < peer.chaos.packet_loss_rate {
            mem_sent_history_commit(peer, peer.local_seq, now_ms, false)
            peer.local_seq += 1
            peer.send_offset = size_of(Datagram_Header)
            peer.pending_subpkts = 0
            return true
        }
        if peer.chaos.simulated_rtt_ms > 0 {
            res_sleep_ms(peer.chaos.simulated_rtt_ms)
        }
    }

    seq := peer.local_seq
    op_write_datagram_header(peer, seq)
    peer.local_seq += 1

    if _, ok := res_udp_send(socket, peer.send_buf[:peer.send_offset], target); !ok {
        peer.local_seq -= 1
        peer.backpressure_events += 1
        return false
    }

    mem_sent_history_commit(peer, seq, now_ms, true)
    peer.last_send_ms    = now_ms
    peer.send_offset     = size_of(Datagram_Header)
    peer.pending_subpkts = 0
    return true
}

peer_update_send :: proc(peer: ^Peer_Transport, socket: net.UDP_Socket, target: net.Endpoint) {
    now_ms := res_now_ms()
    check_retransmits(peer, now_ms)
    reassembly_cleanup(peer, now_ms)
    cleanup_seen_msg_ids(peer, now_ms)

    if peer.send_offset == 0 do peer.send_offset = size_of(Datagram_Header)

    order, order_count := op_sort_channels_by_priority(peer)

    for oi in 0 ..< order_count {
        cq := peer.channels[order[oi]]
        update_channel_tokens(cq, now_ms)

        head := sync.atomic_load(&cq.head)
        tail := sync.atomic_load(&cq.tail)

        for curr := tail; curr < head; curr += 1 {
            slot := curr & (QUEUE_CAP - 1)
            entry := &cq.entries[slot]

            if !entry.is_valid {
                if curr == sync.atomic_load(&cq.tail) do sync.atomic_store(&cq.tail, curr + 1)
                continue
            }
            if entry.msg.expire_at > 0 && now_ms >= entry.msg.expire_at {
                mem_bytes_free(&entry.msg.payload)
                entry.is_valid = false
                cq.dropped_ttl += 1
                if curr == sync.atomic_load(&cq.tail) do sync.atomic_store(&cq.tail, curr + 1)
                continue
            }

            payload_len := len(entry.msg.payload)
            if cq.tokens < f32(payload_len) do break

            total_frags := u16((payload_len + FRAG_BODY_MAX - 1) / FRAG_BODY_MAX)
            if total_frags == 0 do total_frags = 1

            if total_frags > MAX_FRAGMENTS {
                cq.dropped_oversized += 1
                mem_bytes_free(&entry.msg.payload)
                entry.is_valid = false
                sync.atomic_store(&cq.tail, curr + 1)
                continue
            }

            for f_idx in 0 ..< total_frags {
                start     := int(f_idx) * FRAG_BODY_MAX
                end       := min(start + FRAG_BODY_MAX, payload_len)
                frag_size := end - start

                if peer.send_offset + size_of(Fragment_Header) + frag_size > MAX_MTU {
                    if !flush_send_buffer(peer, socket, target, now_ms) do return
                }
                op_write_fragment(peer, &entry.msg, f_idx, total_frags, start, frag_size)
            }

            if cq.config.reliable {
                mem_pending_reliable_push(peer, Sent_Fragment{
                    channel_id = cq.config.id,
                    msg        = entry.msg,
                })
            } else {
                mem_bytes_free(&entry.msg.payload)
            }
            entry.msg.payload = nil

            cq.tokens -= f32(payload_len)
            entry.is_valid = false
            sync.atomic_store(&cq.tail, curr + 1)
        }
    }

    has_payload   := peer.pending_subpkts > 0
    keepalive_due := now_ms - peer.last_send_ms >= peer.params.keepalive_ms
    if has_payload || keepalive_due {
        flush_send_buffer(peer, socket, target, now_ms)
    }
}

@(private = "file")
orch_process_incoming_into :: proc(peer: ^Peer_Transport, raw_bytes: []byte, out: ^[dynamic]Message) {
    mem_msg_list_reset(out)
    if len(raw_bytes) < size_of(Datagram_Header) do return

    dg_hdr := (^Datagram_Header)(&raw_bytes[0])^
    now_ms := res_now_ms()
    peer.last_recv_ms = now_ms

    op_update_recv_ack_mask(peer, dg_hdr.seq)
    process_incoming_acks(peer, dg_hdr.ack_seq, dg_hdr.ack_bitfield, now_ms)

    offset := size_of(Datagram_Header)
    for _ in 0 ..< dg_hdr.subpacket_count {
        if offset + size_of(Fragment_Header) > len(raw_bytes) do break
        f_hdr := (^Fragment_Header)(&raw_bytes[offset])^
        offset += size_of(Fragment_Header)

        if offset + int(f_hdr.payload_len) > len(raw_bytes) do break
        payload_slice := raw_bytes[offset : offset + int(f_hdr.payload_len)]
        offset += int(f_hdr.payload_len)

        if f_hdr.frag_total == 0 || f_hdr.frag_total > MAX_FRAGMENTS || f_hdr.frag_idx >= f_hdr.frag_total {
            continue
        }

        if f_hdr.frag_total == 1 {
            deliver_message(peer, Message{
                id         = f_hdr.msg_id,
                channel_id = f_hdr.channel_id,
                payload    = mem_bytes_clone(payload_slice),
                order_seq  = f_hdr.order_seq,
            }, out, now_ms)
        } else {
            re_msg := mem_reassembly_get_or_alloc(peer, f_hdr, now_ms)
            if f_hdr.frag_total != re_msg.total_frags do continue

            if !re_msg.recvd_mask[f_hdr.frag_idx] {
                re_msg.recvd_mask[f_hdr.frag_idx] = true
                re_msg.recvd_frags += 1

                frag_offset := int(f_hdr.frag_idx) * FRAG_BODY_MAX
                copy(re_msg.payload[frag_offset:], payload_slice)
                if f_hdr.frag_idx == re_msg.total_frags - 1 {
                    re_msg.real_len = frag_offset + int(f_hdr.payload_len)
                }

                if re_msg.recvd_frags == re_msg.total_frags {
                    final_len := re_msg.real_len if re_msg.real_len >= 0 else len(re_msg.payload)
                    msg := Message{
                        id         = re_msg.msg_id,
                        channel_id = re_msg.channel_id,
                        payload    = mem_bytes_clone(re_msg.payload[:final_len]),
                        order_seq  = re_msg.order_seq,
                    }
                    mem_reassembly_remove(peer, f_hdr.msg_id)
                    deliver_message(peer, msg, out, now_ms)
                }
            }
        }
    }
}

// ============================================================================
// 2. UDP КЛИЕНТ И СЕРВЕР
// ============================================================================

connect_to_server :: proc(ip: string, port: int, cfg := Net_Config{}) -> (Client, bool) {
    c: Client
    if !net_config_valid(cfg) do return c, false

    sock, target, ok := res_udp_open_client(ip, port, cfg.socket_buffer_bytes)
    if !ok do return c, false

    c.open   = true
    c.socket = sock
    c.server = target
    mem_client_init(&c, cfg)
    peer_setup(&c.peer, c.cfg)
    return c, true
}

client_disconnect :: proc(c: ^Client) {
    if c == nil do return
    if c.open do res_udp_close(c.socket)
    mem_client_destroy(c)
}

client_send :: proc(c: ^Client, channel_id: u8, raw_payload: []byte, opts := Send_Options{}) -> bool {
    if c == nil || !c.open do return false
    return send_raw(&c.peer, channel_id, raw_payload, opts)
}

client_get_packets :: proc(c: ^Client) -> []Network_Event {
    if c == nil || !c.open do return nil
    mem_events_clear(&c.events)
    now_ms := res_now_ms()

    for {
        bytes_read, remote, ok := res_udp_recv(c.socket, c.recv_buf[:])
        if !ok do break
        if remote == c.server {
            orch_process_incoming_into(&c.peer, c.recv_buf[:bytes_read], &c.peer.recv_msg_scratch)
            for msg in c.peer.recv_msg_scratch {
                mem_events_push(&c.events, Network_Event{
                    type    = .Data_Received,
                    channel = msg.channel_id,
                    payload = msg.payload, // Владение переходит в event -> освобождается в mem_events_clear
                })
            }
        }
    }

    peer_update_send(&c.peer, c.socket, c.server)

    if !peer_is_alive(&c.peer, now_ms) {
        if !c.disconnect_reported {
            c.disconnect_reported = true
            mem_events_push(&c.events, Network_Event{type = .Client_Disconnected})
        }
    } else {
        c.disconnect_reported = false
    }
    return c.events[:]
}

start_server :: proc(port: int, cfg := Net_Config{}) -> (Server, bool) {
    s: Server
    if !net_config_valid(cfg) do return s, false

    sock, ok := res_udp_open_server(port, cfg.socket_buffer_bytes)
    if !ok do return s, false

    s.open   = true
    s.socket = sock
    mem_server_init(&s, cfg)
    return s, true
}

server_stop :: proc(s: ^Server) {
    if s == nil do return
    if s.open do res_udp_close(s.socket)
    mem_server_destroy(s)
}

server_send :: proc(s: ^Server, endpoint: net.Endpoint, channel_id: u8, raw_payload: []byte, opts := Send_Options{}) -> bool {
    if s == nil || !s.open do return false
    if peer, ok := s.peers[endpoint]; ok {
        return send_raw(peer, channel_id, raw_payload, opts)
    }
    return false
}

server_broadcast :: proc(s: ^Server, channel_id: u8, raw_payload: []byte, opts := Send_Options{}) {
    if s == nil || !s.open do return
    for _, peer in s.peers {
        send_raw(peer, channel_id, raw_payload, opts)
    }
}

server_get_packets :: proc(s: ^Server) -> []Network_Event {
    if s == nil || !s.open do return nil
    mem_events_clear(&s.events)
    now_ms := res_now_ms()

    for {
        bytes_read, remote, ok := res_udp_recv(s.socket, s.recv_buf[:])
        if !ok do break

        peer, exists := s.peers[remote]
        if !exists {
            peer = mem_peer_alloc_new()
            peer_setup(peer, s.cfg)
            mem_server_put_peer(s, remote, peer)
            mem_events_push(&s.events, Network_Event{type = .Client_Connected, endpoint = remote})
        }

        orch_process_incoming_into(peer, s.recv_buf[:bytes_read], &peer.recv_msg_scratch)
        for msg in peer.recv_msg_scratch {
            mem_events_push(&s.events, Network_Event{
                type     = .Data_Received,
                endpoint = remote,
                channel  = msg.channel_id,
                payload  = msg.payload,
            })
        }
    }

    mem_dead_reset(&s.dead_scratch)
    for endpoint, peer in s.peers {
        peer_update_send(peer, s.socket, endpoint)
        if !peer_is_alive(peer, now_ms) {
            mem_events_push(&s.events, Network_Event{type = .Client_Disconnected, endpoint = endpoint})
            mem_dead_push(&s.dead_scratch, endpoint)
        }
    }

    for endpoint in s.dead_scratch {
        mem_server_remove_peer(s, endpoint)
    }
    return s.events[:]
}

// ============================================================================
// 3. TCP (Протокольно-независимый транспорт)
// ============================================================================

tcp_connect :: proc(ip: string, port: int) -> (TCP_Client, bool) {
    c: TCP_Client
    sock, ep, ok := res_tcp_connect(ip, port)
    if !ok do return c, false

    c.open = true
    mem_tcp_client_init(&c, mem_tcp_conn_alloc(sock, ep))
    return c, true
}

tcp_client_send :: proc(c: ^TCP_Client, raw_payload: []byte) -> bool {
    if c == nil || !c.open do return false
    return _tcp_queue(c.conn, raw_payload)
}

tcp_client_poll :: proc(c: ^TCP_Client) -> []Network_Event {
    if c == nil || !c.open do return nil
    mem_events_clear(&c.events)
    if c.conn == nil do return c.events[:]

    _tcp_flush(c.conn)
    _tcp_read(c.conn, c.scratch[:])
    _tcp_extract(c.conn, &c.events)

    if c.conn.dead && !c.disconnect_reported {
        c.disconnect_reported = true
        mem_events_push(&c.events, Network_Event{type = .Client_Disconnected, endpoint = c.conn.endpoint})
    }
    return c.events[:]
}

tcp_client_close :: proc(c: ^TCP_Client) {
    if c == nil do return
    mem_tcp_client_destroy(c)
}

tcp_listen :: proc(port: int) -> (TCP_Server, bool) {
    s: TCP_Server
    sock, ok := res_tcp_listen(port)
    if !ok do return s, false

    s.open     = true
    s.listener = sock
    mem_tcp_server_init(&s)
    return s, true
}

tcp_server_send :: proc(s: ^TCP_Server, endpoint: net.Endpoint, raw_payload: []byte) -> bool {
    if s == nil || !s.open do return false
    conn, ok := s.conns[endpoint]
    if !ok do return false
    return _tcp_queue(conn, raw_payload)
}

tcp_server_broadcast :: proc(s: ^TCP_Server, raw_payload: []byte) {
    if s == nil || !s.open do return
    for _, conn in s.conns do _tcp_queue(conn, raw_payload)
}

tcp_server_poll :: proc(s: ^TCP_Server) -> []Network_Event {
    if s == nil || !s.open do return nil
    mem_events_clear(&s.events)
    for {
        client, src, ok := res_tcp_accept(s.listener)
        if !ok do break
        mem_tcp_server_put_conn(s, src, mem_tcp_conn_alloc(client, src))
        mem_events_push(&s.events, Network_Event{type = .Client_Connected, endpoint = src})
    }

    mem_dead_reset(&s.dead_scratch)
    for endpoint, conn in s.conns {
        _tcp_flush(conn)
        _tcp_read(conn, s.scratch[:])
        _tcp_extract(conn, &s.events)
        if conn.dead do mem_dead_push(&s.dead_scratch, endpoint)
    }

    for endpoint in s.dead_scratch {
        mem_tcp_server_remove_conn(s, endpoint)
        mem_events_push(&s.events, Network_Event{type = .Client_Disconnected, endpoint = endpoint})
    }
    return s.events[:]
}

tcp_server_close :: proc(s: ^TCP_Server) {
    if s == nil do return
    if s.open do res_tcp_close_socket(s.listener)
    mem_tcp_server_destroy(s)
}

@(private = "file")
_tcp_queue :: proc(c: ^TCP_Conn, raw: []byte) -> bool {
    if c == nil || c.dead do return false
    if !mem_tcp_outbuf_push_frame(c, raw) do return false
    _tcp_flush(c)
    return true
}

@(private = "file")
_tcp_flush :: proc(c: ^TCP_Conn) {
    for len(c.outbuf) > 0 && !c.dead {
        n, err := res_tcp_send(c.socket, c.outbuf[:])
        if n > 0 do mem_tcp_outbuf_consume(c, n)
        if err != nil {
            if err != .Would_Block do c.dead = true
            return
        }
        if n == 0 do return
    }
}

@(private = "file")
_tcp_read :: proc(c: ^TCP_Conn, scratch: []byte) {
    for !c.dead {
        n, err := res_tcp_recv(c.socket, scratch)
        if err != nil {
            if err != .Would_Block do c.dead = true
            return
        }
        if n == 0 {
            c.dead = true
            return
        }
        mem_tcp_inbuf_append(c, scratch[:n])
    }
}

@(private = "file")
_tcp_extract :: proc(c: ^TCP_Conn, events: ^[dynamic]Network_Event) {
    off := 0
    for off < len(c.inbuf) && !c.dead {
        frame, consumed, status := op_tcp_extract_frame(c.inbuf[off:])
        switch status {
        case .Incomplete:
            mem_tcp_inbuf_consume(c, off)
            return
        case .Invalid:
            c.dead = true
            return
        case .Ok:
            if consumed <= 0 {
                c.dead = true
                return
            }
            mem_events_push(events, Network_Event{
                type     = .Data_Received,
                endpoint = c.endpoint,
                payload  = mem_bytes_clone(frame),
            })
            off += consumed
        }
    }
    mem_tcp_inbuf_consume(c, off)
}

// ============================================================================
// 4. INBOX / OUTBOX
// ============================================================================

inbox_pull_client :: proc(inbox: ^Inbox, c: ^Client) {
    mem_inbox_append_cloned(inbox, client_get_packets(c))
}

inbox_pull_server :: proc(inbox: ^Inbox, s: ^Server) {
    mem_inbox_append_cloned(inbox, server_get_packets(s))
}

inbox_pull_tcp_client :: proc(inbox: ^Inbox, c: ^TCP_Client) {
    mem_inbox_append_cloned(inbox, tcp_client_poll(c))
}

inbox_pull_tcp_server :: proc(inbox: ^Inbox, s: ^TCP_Server) {
    mem_inbox_append_cloned(inbox, tcp_server_poll(s))
}

outbox_to_server :: proc(o: ^Outbox, channel: u8, raw_payload: []byte, opts := Send_Options{}) {
    mem_outbox_push(o, Outgoing{
        target  = .Peer,
        channel = channel,
        payload = mem_bytes_clone(raw_payload),
        opts    = opts,
    })
}

outbox_to :: proc(o: ^Outbox, endpoint: net.Endpoint, channel: u8, raw_payload: []byte, opts := Send_Options{}) {
    mem_outbox_push(o, Outgoing{
        target   = .Endpoint,
        endpoint = endpoint,
        channel  = channel,
        payload  = mem_bytes_clone(raw_payload),
        opts     = opts,
    })
}

outbox_to_owned :: proc(o: ^Outbox, endpoint: net.Endpoint, channel: u8, owned_payload: []byte, opts := Send_Options{}) {
    mem_outbox_push(o, Outgoing{
        target   = .Endpoint,
        endpoint = endpoint,
        channel  = channel,
        payload  = owned_payload,
        opts     = opts,
    })
}

outbox_broadcast :: proc(o: ^Outbox, channel: u8, raw_payload: []byte, opts := Send_Options{}) {
    mem_outbox_push(o, Outgoing{
        target  = .Broadcast,
        channel = channel,
        payload = mem_bytes_clone(raw_payload),
        opts    = opts,
    })
}

outbox_flush_client :: proc(o: ^Outbox, c: ^Client) {
    for &it in o.items {
        if it.target != .Peer || !client_send(c, it.channel, it.payload, it.opts) do o.failed += 1
    }
    outbox_clear(o)
}

outbox_flush_server :: proc(o: ^Outbox, s: ^Server) {
    for &it in o.items {
        switch it.target {
        case .Endpoint:  if !server_send(s, it.endpoint, it.channel, it.payload, it.opts) do o.failed += 1
        case .Broadcast: server_broadcast(s, it.channel, it.payload, it.opts)
        case .Peer:      o.failed += 1
        }
    }
    outbox_clear(o)
}

outbox_flush_tcp_client :: proc(o: ^Outbox, c: ^TCP_Client) {
    for &it in o.items {
        if it.target != .Peer || !tcp_client_send(c, it.payload) do o.failed += 1
    }
    outbox_clear(o)
}

outbox_flush_tcp_server :: proc(o: ^Outbox, s: ^TCP_Server) {
    for &it in o.items {
        switch it.target {
        case .Endpoint:  if !tcp_server_send(s, it.endpoint, it.payload) do o.failed += 1
        case .Broadcast: tcp_server_broadcast(s, it.payload)
        case .Peer:      o.failed += 1
        }
    }
    outbox_clear(o)
}