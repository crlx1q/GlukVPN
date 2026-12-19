//! Native code for the existing production Flutter app. No network ownership,
//! UI server or dependencies. C ABI v1 and fixed-width scalars across OSes.
#![deny(unsafe_op_in_unsafe_fn)]
use std::fmt::Write;
use std::slice;

#[unsafe(no_mangle)]
pub extern "C" fn gluk_abi_v1() -> u32 {
    1
}

/// Unknown ping is represented by i32::MIN; unknown load is NaN;
/// reserves are NaN for missing values. Otherwise preserve baseline weights.
#[unsafe(no_mangle)]
pub extern "C" fn gluk_rank_v1(
    ping: i32,
    load: f64,
    capacity: f64,
    peers: f64,
    preferred_country: u8,
) -> f64 {
    let latency = match ping {
        i32::MIN => 0.55,
        -2_147_483_647..=20 => 1.0,
        300.. => 0.0,
        _ => 1.0 - f64::from(ping - 20) / 280.0,
    };
    let load = if load.is_nan() {
        0.6
    } else {
        1.0 - load.clamp(0.0, 100.0) / 100.0
    };
    let headroom = if capacity.is_finite() && capacity > 0.0 && peers.is_finite() {
        ((capacity - peers) / capacity).clamp(0.0, 1.0)
    } else {
        0.6
    };
    let mut score = 0.55 * latency + 0.30 * load + 0.15 * headroom;
    if preferred_country == 1 {
        score += 0.06;
    }
    score
}

// IPC values deliberately fixed and not tied to enum declaration order.
// Server bits: zero = unavailable, 1 = seen, 2 = subscription active, 4 = peer ready.
#[unsafe(no_mangle)]
pub extern "C" fn gluk_tunnel_verdict_v1(
    state: u8,
    last_handshake_unix: i64,
    now_unix_ms: i64,
    stale_after_ms: i64,
    server: u8,
    traffic_observed: u8,
) -> u8 {
    match state {
        0 | 2 => return 1, // bringing up
        1 => return 2,     // down
        4 => return 3,     // tearing down
        5 => return 5,     // error
        6 => return 4,     // service unavailable
        7 => return 6,     // denied
        3 => (),           // service alone isn't enough
        _ => return 5,
    }
    if server & 1 != 0 && server & 2 == 0 {
        return 7;
    }
    if last_handshake_unix <= 0 {
        return 8;
    }
    let last = last_handshake_unix.saturating_mul(1000);
    if last > now_unix_ms.saturating_add(30_000) {
        return 12; // do not mark a far-future timestamp as a fresh handshake
    }
    if stale_after_ms < 0 || now_unix_ms.saturating_sub(last).max(0) > stale_after_ms {
        return 9;
    }
    if server & 1 != 0 && server & 4 == 0 {
        return 10;
    }
    if traffic_observed != 1 {
        return 11;
    }
    0
}

// WireGuard config preserves the client's canonical byte layout. A caller supplies
// eight user/control-plane fields joined by LF; the framing and input bounds are
// validated first, so no line can be interpreted as a new wg directive.
// All buffers stay caller-owned. No capture, disk I/O or logs.
fn render(input: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(input).ok()?;
    let mut parts = text.split('\n');
    let key = parts.next()?;
    let address = parts.next()?;
    let dns = parts.next()?;
    let mtu = parts.next()?;
    let peer = parts.next()?;
    let allowed = parts.next()?;
    let endpoint = parts.next()?;
    let keepalive = parts.next()?;
    if parts.next().is_some()
        || [key, address, peer, endpoint]
            .iter()
            .any(|s| s.trim().is_empty())
        || ![key, address, dns, peer, allowed, endpoint]
            .iter()
            .all(|s| s.len() <= 4096 && s.bytes().all(|c| c.is_ascii_graphic() || c == b' '))
        || !(576..=65535).contains(&mtu.parse::<u16>().ok()?)
    {
        return None;
    }
    let _: u16 = keepalive.parse().ok()?;
    let mut out = String::with_capacity(text.len() + 192);
    writeln!(out, "[Interface]\nPrivateKey = {key}\nAddress = {address}").ok()?;
    if !dns.is_empty() {
        writeln!(out, "DNS = {dns}").ok()?;
    }
    let allowed = if allowed.is_empty() {
        "0.0.0.0/0"
    } else {
        allowed
    };
    writeln!(out, "MTU = {mtu}\n\n[Peer]\nPublicKey = {peer}\nAllowedIPs = {allowed}\nEndpoint = {endpoint}\nPersistentKeepalive = {keepalive}").ok()?;
    Some(out)
}

const MAX_CONFIG_SIZE: usize = 16 * 1024;

#[unsafe(no_mangle)]
/// Return a positive UTF-8 byte count, or -1 (malformed), -2 (short output).
///
/// # Safety
/// The caller owns two separate byte allocations, live for this call, of the
/// indicated size. Input and output cannot overlap. No pointers are retained.
pub unsafe extern "C" fn gluk_wg_render_v1(
    input: *const u8,
    input_len: u32,
    output: *mut u8,
    output_cap: u32,
) -> i32 {
    let (input_len, output_cap) = (input_len as usize, output_cap as usize);
    if input.is_null() || input_len == 0 || input_len > MAX_CONFIG_SIZE {
        return -1;
    }
    if output.is_null() || output_cap > MAX_CONFIG_SIZE + 512 {
        return -2;
    }
    let bytes = unsafe { slice::from_raw_parts(input, input_len) };
    let Some(out) = render(bytes) else {
        return -1;
    };
    let mut bytes = out.into_bytes();
    let len = bytes.len();
    let result = if len > output_cap {
        -2
    } else {
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), output, len);
        }
        len as i32
    };
    for byte in &mut bytes {
        // Small temporary buffer holds the private key; avoid retaining it in
        // freed Rust allocator pages. Caller still owns independent copies.
        unsafe {
            std::ptr::write_volatile(byte, 0);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canonical_layout() {
        let cfg = render(b"sample-private\n10.8.0.5/32\n1.1.1.1, 1.0.0.1\n1420\nsample-public\n0.0.0.0/0, ::/0\nedge.example.test:51820\n25").unwrap();
        assert_eq!(
            cfg,
            "[Interface]\nPrivateKey = sample-private\nAddress = 10.8.0.5/32\nDNS = 1.1.1.1, 1.0.0.1\nMTU = 1420\n\n[Peer]\nPublicKey = sample-public\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = edge.example.test:51820\nPersistentKeepalive = 25\n"
        );
    }

    #[test]
    fn default_routes_and_absent_dns() {
        let cfg = render(b"k\n10.0.0.5/32\n\n1420\np\n\n[2001:db8::1]:51820\n0").unwrap();
        assert!(!cfg.contains("DNS"));
        assert!(cfg.contains("AllowedIPs = 0.0.0.0/0"));
    }

    #[test]
    fn malformed_config_does_not_leak_or_copy() {
        let input = b"k\r\n10.0.0.5/32\n\n1420\np\n\nedge.example.test:51820\n0";
        let mut output = [0x77; 512];
        assert_eq!(
            unsafe {
                gluk_wg_render_v1(
                    input.as_ptr(),
                    input.len() as u32,
                    output.as_mut_ptr(),
                    output.len() as u32,
                )
            },
            -1
        );
        assert!(output.iter().all(|b| *b == 0x77));
    }

    #[test]
    fn ffi_checks_bounds() {
        assert_eq!(
            unsafe { gluk_wg_render_v1(std::ptr::null(), 2, std::ptr::null_mut(), 2) },
            -1
        );
        let input = b"k\n10.0.0.5/32\n\n1420\np\n\nedge.example.test:51820\n0";
        let mut output = [0x77; 2];
        assert_eq!(
            unsafe {
                gluk_wg_render_v1(input.as_ptr(), input.len() as u32, output.as_mut_ptr(), 2)
            },
            -2
        );
        assert_eq!(output, [0x77; 2]);
    }

    #[test]
    fn ranking_preserves_baseline_weights() {
        let check = |a: f64, b: f64| assert!((a - b).abs() < 1e-12);
        check(gluk_rank_v1(20, 0.0, 10.0, 0.0, 0), 1.0);
        check(gluk_rank_v1(300, 900.0, 10.0, 11.0, 0), 0.0);
        check(
            gluk_rank_v1(i32::MIN, f64::NAN, f64::NAN, f64::NAN, 0),
            0.5725,
        );
        check(gluk_rank_v1(160, 50.0, 100.0, 70.0, 1), 0.53);
    }

    #[test]
    fn tunnel_verdict_complete_state_and_proof_matrix() {
        let cases = [
            ((0, 900, 0, 0), 1),
            ((1, 900, 0, 0), 2),
            ((2, 900, 0, 0), 1),
            ((4, 900, 0, 0), 3),
            ((5, 900, 0, 0), 5),
            ((6, 900, 0, 0), 4),
            ((7, 900, 0, 0), 6),
            ((255, 900, 0, 0), 5),
            ((3, 900, 1, 1), 7),
            ((3, 0, 7, 1), 8),
            ((3, 819, 7, 1), 9),
            ((3, 820, 7, 1), 0),
            ((3, 900, 3, 1), 10),
            ((3, 900, 0, 0), 11),
            ((3, 900, 0, 1), 0),
            ((3, 900, 7, 1), 0),
            ((3, 1030, 7, 1), 0),
            ((3, 1031, 7, 1), 12),
            ((3, i64::MAX, 7, 1), 12),
        ];
        for ((state, last, server, traffic), expected) in cases {
            assert_eq!(
                gluk_tunnel_verdict_v1(state, last, 1_000_000, 180_000, server, traffic),
                expected
            );
        }
    }
}
