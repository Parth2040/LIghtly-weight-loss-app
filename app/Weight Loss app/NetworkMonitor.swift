//
//  NetworkMonitor.swift
//  Light: Weight Loss Tracker
//
//  Connectivity awareness + the shared "offline" UI. The app is local-first
//  (weigh-ins, charts and calendar all read the on-device cache), so losing the
//  network never blanks those screens — but network-only surfaces (the AI coach,
//  the paywall) show a proper "No Internet Connection" screen instead, and a thin
//  banner tells the user their changes will sync when they're back online.
//

import Foundation
import Network
import SwiftUI

@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    /// Whether the device currently has a usable network path. Starts optimistic
    /// so the UI doesn't flash "offline" during the first path evaluation.
    private(set) var isConnected: Bool = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.light.network-monitor")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let wasConnected = self.isConnected
                self.isConnected = connected
                // When connectivity is restored, flush anything queued while offline.
                if connected && !wasConnected {
                    await SyncManager.shared.syncPending()
                }
            }
        }
        monitor.start(queue: queue)
    }
}

// MARK: - Offline UI

/// Full-screen state for network-only surfaces (coach, paywall gate).
struct NoInternetView: View {
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "wifi.slash")
                .font(.system(size: 52))
                .foregroundColor(.secondary)
            Text("No Internet Connection")
                .font(.system(size: 20, weight: .semibold))
            Text("Please check your connection and try again. Your saved data is still available offline.")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            if let onRetry {
                Button(action: onRetry) {
                    Text("Try Again")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
                }
                .padding(.top, 8)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

/// Thin non-blocking banner shown above the tab shell while offline.
struct OfflineBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 12, weight: .semibold))
            Text("No internet connection — changes will sync when you're back online.")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .background(Color(.systemGray))
    }
}
