//
//  RateLimiter.swift
//  TorrentKit — Session
//
//  A token-bucket rate limiter (actor) for global down/up byte caps. `consume`
//  suspends until enough tokens have refilled at the configured bytes/sec; a rate
//  of 0 means unlimited (no suspension). Local peers can bypass the limiter when
//  `limitLocalPeerRates == false`.
//

import Foundation

/// A token-bucket limiter for one direction's byte rate.
actor RateLimiter {
    /// Bytes per second; 0 = unlimited.
    private var ratePerSecond: Int
    /// Available tokens (bytes), capped at the bucket size.
    private var tokens: Double
    /// The bucket capacity in bytes (one second's worth, min a single block).
    private var capacity: Double
    private var lastRefill: ContinuousClock.Instant
    private let clock = ContinuousClock()

    init(bytesPerSecond: Int) {
        self.ratePerSecond = max(0, bytesPerSecond)
        self.capacity = Self.capacity(for: ratePerSecond)
        self.tokens = capacity
        self.lastRefill = ContinuousClock().now
    }

    /// Updates the limit live; resets the bucket capacity.
    func setRate(bytesPerSecond: Int) {
        ratePerSecond = max(0, bytesPerSecond)
        capacity = Self.capacity(for: ratePerSecond)
        tokens = min(tokens, capacity)
    }

    /// Consumes `byteCount` tokens, suspending until they are available.
    ///
    /// - Parameter exempt: when `true` (e.g. a local peer with limiting disabled),
    ///   returns immediately without consuming.
    func consume(_ byteCount: Int, exempt: Bool = false) async {
        guard !exempt, ratePerSecond > 0, byteCount > 0 else { return }
        let needed = Double(byteCount)
        while true {
            refill()
            if tokens >= needed || needed > capacity {
                // Allow oversize requests through once enough for the cap accrues.
                tokens -= min(needed, tokens)
                return
            }
            let deficit = needed - tokens
            let waitSeconds = deficit / Double(ratePerSecond)
            do {
                try await Task.sleep(for: .seconds(min(max(waitSeconds, 0.001), 1.0)))
            } catch {
                return  // cancelled
            }
        }
    }

    private func refill() {
        guard ratePerSecond > 0 else { return }
        let now = clock.now
        let elapsed = lastRefill.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        if seconds > 0 {
            tokens = min(capacity, tokens + seconds * Double(ratePerSecond))
            lastRefill = now
        }
    }

    private static func capacity(for rate: Int) -> Double {
        // One second of tokens, but at least one full block so a single block can
        // always eventually pass even at very low rates.
        Double(max(rate, BlockRequest.standardBlockLength))
    }
}
