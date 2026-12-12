import SwiftUI
import UIKit

struct DiscoveryView: View {
    @ObservedObject var model: SonixLinkModel
    @State private var manualHost = ""
    @State private var manualPort = String(PlayerClient.defaultPort)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("Connect to your Sonix Player"))
                            .font(.largeTitle.bold())
                        Text(L10n.string("Make sure SonixLink is enabled on your player and both devices are on the same Wi‑Fi network."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            if model.searching { ProgressView() }
                            Text(model.searching
                                 ? L10n.string("Searching for players…")
                                 : (model.players.isEmpty ? L10n.string("No player found yet.") : L10n.format("%d player(s) found", model.players.count)))
                                .font(.headline)
                            Spacer()
                            Button {
                                model.startDiscovery()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .accessibilityLabel(L10n.string("Search again"))
                            }
                            .buttonStyle(.bordered)
                        }

                        if !model.players.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(model.players) { player in
                                    Button {
                                        Task { await model.connect(to: player) }
                                    } label: {
                                        HStack(spacing: 14) {
                                            Image(systemName: "hifispeaker.fill")
                                                .font(.title2)
                                                .foregroundStyle(model.accentColor)
                                                .frame(width: 38)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(player.name).font(.headline)
                                                Text(player.address).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .contentShape(Rectangle())
                                        .padding(.vertical, 12)
                                    }
                                    .buttonStyle(.plain)
                                    if player.id != model.players.last?.id { Divider() }
                                }
                            }
                            .padding(.horizontal, 14)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.string("Connect manually"))
                            .font(.headline)
                        HStack(spacing: 10) {
                            TextField(L10n.string("Host or IP address"), text: $manualHost)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(12)
                                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), fallback: .thin)
                            TextField(L10n.string("Port"), text: $manualPort)
                                .keyboardType(.numberPad)
                                .frame(width: 84)
                                .padding(12)
                                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), fallback: .thin)
                        }
                        Button {
                            Task {
                                await model.connect(
                                    host: manualHost,
                                    port: Int(manualPort) ?? PlayerClient.defaultPort,
                                    name: manualHost
                                )
                            }
                        } label: {
                            Label(L10n.string("Connect"), systemImage: "link")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(model.accentColor)
                        .disabled(manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(16)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.string("Bluetooth connection attempts (experimental)"))
                            .font(.headline)

                        Button {
                            model.attemptRFCOMM()
                        } label: {
                            Label(L10n.string("Try Bluetooth Classic (RFCOMM)"), systemImage: "antenna.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            model.attemptGATT()
                        } label: {
                            HStack {
                                if model.isProbingBluetooth { ProgressView().controlSize(.small) }
                                Label(L10n.string("Try Bluetooth LE (GATT)"), systemImage: "dot.radiowaves.left.and.right")
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isProbingBluetooth)

                        if model.isProbingBluetooth {
                            Text(L10n.string("Searching for the SonixLink BLE service…"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if let status = model.bluetoothProbeStatus {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        Text(L10n.string("These are diagnostic attempts, not working Bluetooth transports yet. The current player firmware provides RFCOMM; GATT data transport is not implemented."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text(L10n.string("Local network access is required for automatic discovery and player control."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("SonixLink")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct SyncView: View {
    @ObservedObject var model: SonixLinkModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(model.accentColor)
                Text(model.playerName.isEmpty ? L10n.string("Connecting to player…") : model.playerName)
                    .font(.title2.bold())
                if model.isSyncing || model.isConnecting {
                    ProgressView()
                        .controlSize(.large)
                        .tint(model.accentColor)
                }
                Text(model.syncMessage)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                if let error = model.syncError {
                    Text(error)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                if !model.isSyncing && !model.isConnecting {
                    Button {
                        Task { await model.synchronize() }
                    } label: {
                        Label(L10n.string("Try again"), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.accentColor)
                    .padding(.horizontal, 28)
                }
                Spacer()
                if !model.isSyncing && !model.isConnecting {
                    if model.canReturnToLibrary {
                        Button(L10n.string("Return to library")) { model.returnToLibrary() }
                            .padding(.bottom, 12)
                    } else {
                        Button(L10n.string("Back to player search")) { Task { await model.disconnect() } }
                            .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding()
            .navigationTitle(L10n.string("Syncing library"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if model.canReturnToLibrary && !model.isSyncing && !model.isConnecting {
                        Button(L10n.string("Return")) { model.returnToLibrary() }
                    }
                }
            }
        }
    }
}
