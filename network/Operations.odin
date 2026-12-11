package network

op_next_msg_id :: #force_inline proc "contextless" (peer: ^Peer_Transport) -> u32 {
    id := peer.next_msg_id
    if id == 0 do id = 1
    peer.next_msg_id = id + 1
    if peer.next_msg_id == 0 do peer.next_msg_id = 1
    return id
}

default_transport_params :: proc "contextless" () -> Transport_Params {
    return Transport_Params{
        rto_initial_ms         = RTO_INITIAL_MS,
        rto_min_ms             = RTO_MIN_MS,
        rto_max_ms             = RTO_MAX_MS,
        max_retries            = MAX_RETRIES,
        max_backoff_shift      = MAX_BACKOFF_SHIFT,
        keepalive_ms           = KEEPALIVE_MS,
        connection_timeout_ms  = CONNECTION_TIMEOUT_MS,
        reassembly_timeout_ms  = REASSEMBLY_TIMEOUT_MS,
        seen_msg_id_ttl_ms     = SEEN_MSG_ID_TTL_MS,
        ordered_gap_timeout_ms = ORDERED_GAP_TIMEOUT_MS,
        kernel_high_watermark  = HIGH_WATERMARK_BYTES,
    }
}

resolve_transport_params :: proc "contextless" (p: Transport_Params) -> Transport_Params {
    d := default_transport_params()
    r := p
    if r.rto_initial_ms         == 0 do r.rto_initial_ms         = d.rto_initial_ms
    if r.rto_min_ms             == 0 do r.rto_min_ms             = d.rto_min_ms
    if r.rto_max_ms             == 0 do r.rto_max_ms             = d.rto_max_ms
    if r.max_retries            == 0 do r.max_retries            = d.max_retries
    if r.max_backoff_shift      == 0 do r.max_backoff_shift      = d.max_backoff_shift
    if r.keepalive_ms           == 0 do r.keepalive_ms           = d.keepalive_ms
    if r.connection_timeout_ms  == 0 do r.connection_timeout_ms  = d.connection_timeout_ms
    if r.reassembly_timeout_ms  == 0 do r.reassembly_timeout_ms  = d.reassembly_timeout_ms
    if r.seen_msg_id_ttl_ms     == 0 do r.seen_msg_id_ttl_ms     = d.seen_msg_id_ttl_ms
    if r.ordered_gap_timeout_ms == 0 do r.ordered_gap_timeout_ms = d.ordered_gap_timeout_ms
    if r.kernel_high_watermark  == 0 do r.kernel_high_watermark  = d.kernel_high_watermark
    return r
}

net_config_valid :: proc "contextless" (cfg: Net_Config) -> bool {
    seen: [MAX_CHANNELS]bool
    for ch in cfg.channels {
        if int(ch.id) >= MAX_CHANNELS do return false
        if seen[ch.id] do return false
        seen[ch.id] = true
    }
    return true
}

peer_is_alive :: proc "contextless" (peer: ^Peer_Transport, now_ms: i64) -> bool {
    return now_ms - peer.last_recv_ms < peer.params.connection_timeout_ms
}

current_rto_ms :: proc "contextless" (peer: ^Peer_Transport) -> i64 {
    if peer.srtt_ms <= 0 do return peer.params.rto_initial_ms
    rto := i64(peer.srtt_ms + 4.0 * peer.rttvar_ms)
    if rto < peer.params.rto_min_ms do rto = peer.params.rto_min_ms
    if rto > peer.params.rto_max_ms do rto = peer.params.rto_max_ms
    return rto
}

update_rtt_estimate :: proc "contextless" (peer: ^Peer_Transport, sample_ms: f32) {
    if peer.srtt_ms <= 0 {
        peer.srtt_ms   = sample_ms
        peer.rttvar_ms = sample_ms / 2.0
    } else {
        diff := sample_ms - peer.srtt_ms
        peer.srtt_ms   += 0.125 * diff
        peer.rttvar_ms += 0.25 * (abs(diff) - peer.rttvar_ms)
    }
}

op_peer_stats :: proc "contextless" (peer: ^Peer_Transport, now_ms: i64) -> Peer_Stats {
    if peer == nil do return {}
    return Peer_Stats{
        alive               = peer_is_alive(peer, now_ms),
        srtt_ms             = peer.srtt_ms,
        rttvar_ms           = peer.rttvar_ms,
        rto_ms              = current_rto_ms(peer),
        unacked_packets     = len(peer.sent_history),
        retransmits         = peer.retransmit_count,
        dropped_retries     = peer.messages_dropped_retries,
        backpressure_events = peer.backpressure_events,
    }
}

channel_stats :: proc "contextless" (peer: ^Peer_Transport, channel_id: u8) -> (Channel_Stats, bool) {
    if peer == nil || int(channel_id) >= MAX_CHANNELS do return {}, false
    cq := peer.channels[channel_id]
    if cq == nil do return {}, false
    return Channel_Stats{
        pushed            = cq.pushed_count,
        replaced          = cq.replaced_count,
        dropped_ttl       = cq.dropped_ttl,
        dropped_oversized = cq.dropped_oversized,
    }, true
}

update_channel_tokens :: proc "contextless" (cq: ^Channel_Queue, now_ms: i64) {
    if cq.config.bandwidth_budget_bps == 0 {
        cq.tokens = 999_999_999.0
        return
    }
    delta_sec := f32(now_ms - cq.last_token_ms) / 1000.0
    if delta_sec > 0 {
        cq.tokens += delta_sec * f32(cq.config.bandwidth_budget_bps)
        max_tokens := f32(cq.config.bandwidth_budget_bps) * 2.0
        if cq.tokens > max_tokens do cq.tokens = max_tokens
        cq.last_token_ms = now_ms
    }
}

op_sort_channels_by_priority :: proc "contextless" (peer: ^Peer_Transport) -> (order: [MAX_CHANNELS]u8, count: int) {
    for cq, idx in peer.channels {
        if cq == nil do continue
        order[count] = u8(idx)
        count += 1
    }
    for i in 1 ..< count {
        key := order[i]
        key_prio := peer.channels[key].config.priority
        j := i - 1
        for j >= 0 && peer.channels[order[j]].config.priority < key_prio {
            order[j + 1] = order[j]
            j -= 1
        }
        order[j + 1] = key
    }
    return
}

op_update_recv_ack_mask :: proc "contextless" (peer: ^Peer_Transport, seq: u32) {
    if seq > peer.remote_seq {
        diff := seq - peer.remote_seq
        peer.recv_ack_mask = (peer.recv_ack_mask << diff) | 1 if diff < 64 else 1
        peer.remote_seq = seq
    } else if peer.remote_seq - seq < 64 {
        diff := peer.remote_seq - seq
        peer.recv_ack_mask |= (u64(1) << diff)
    }
}

op_write_datagram_header :: proc "contextless" (peer: ^Peer_Transport, seq: u32) {
    hdr := (^Datagram_Header)(&peer.send_buf[0])
    hdr.seq             = seq
    hdr.ack_seq         = peer.remote_seq
    hdr.ack_bitfield    = peer.recv_ack_mask
    hdr.packet_type     = .Data if peer.pending_subpkts > 0 else .Ping
    hdr.subpacket_count = peer.pending_subpkts
}

op_write_fragment :: proc "contextless" (peer: ^Peer_Transport, msg: ^Message, f_idx, total_frags: u16, start, frag_size: int) {
    f_hdr := (^Fragment_Header)(&peer.send_buf[peer.send_offset])
    f_hdr.msg_id      = msg.id
    f_hdr.channel_id  = msg.channel_id
    f_hdr.frag_idx    = f_idx
    f_hdr.frag_total  = total_frags
    f_hdr.payload_len = u16(frag_size)
    f_hdr.order_seq   = msg.order_seq

    peer.send_offset += size_of(Fragment_Header)
    if frag_size > 0 {
        copy(peer.send_buf[peer.send_offset:], msg.payload[start : start + frag_size])
        peer.send_offset += frag_size
    }
    peer.pending_subpkts += 1
}

op_can_accept_message :: proc "contextless" (cq: ^Channel_Queue, payload_len: int, opts: Send_Options) -> bool {
    if cq == nil do return false
    if payload_len > MAX_MESSAGE_SIZE do return false
    budget := cq.config.bandwidth_budget_bps
    if budget != 0 && f32(payload_len) > 2.0 * f32(budget) do return false
    if cq.config.ordered && (opts.ttl_ms > 0 || opts.replace_key != 0) do return false
    return true
}

op_find_min_reorder_seq :: proc "contextless" (rs: ^Channel_Recv_State) -> (min_seq: u32, ok: bool) {
    for seq in rs.reorder_buffer {
        if !ok || seq < min_seq {
            min_seq = seq
            ok = true
        }
    }
    return
}

op_tcp_extract_frame :: proc "contextless" (inbuf: []byte) -> (frame: []byte, consumed: int, status: Frame_Status) {
    if len(inbuf) < 4 do return nil, 0, .Incomplete
    n := int(inbuf[0]) | int(inbuf[1]) << 8 | int(inbuf[2]) << 16 | int(inbuf[3]) << 24
    if n <= 0 || n > TCP_MAX_FRAME do return nil, 0, .Invalid
    if len(inbuf) - 4 < n do return nil, 0, .Incomplete
    return inbuf[4 : 4 + n], 4 + n, .Ok
}