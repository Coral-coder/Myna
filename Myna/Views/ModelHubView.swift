import SwiftUI

/// The Neural Core: pick a mind, download it over the air, and Myna runs it
/// forever after with no network required.
struct ModelHubView: View {
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        ScrollView {
            VStack(spacing: Omi.Space.sm) {
                header

                ForEach(ModelCatalog.all) { model in
                    ModelCard(model: model)
                }

                storageFooter
            }
            .padding(.horizontal, Omi.Space.md)
            .padding(.top, Omi.Space.xs)
            .padding(.bottom, Omi.Space.xl)
        }
        .scrollIndicators(.hidden)
        .onAppear { modelManager.refreshInstalledStates() }
    }

    private var header: some View {
        Text("Choose the mind behind Myna. Apple Intelligence is built in; the others download once from Hugging Face and run on this iPhone's GPU: offline, private, yours.")
            .font(Omi.Font.subhead)
            .foregroundStyle(Omi.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Omi.Space.xxs)
            .padding(.bottom, Omi.Space.xxs)
    }

    private var storageFooter: some View {
        HStack {
            Image(systemName: "internaldrive")
                .foregroundStyle(Omi.textSecondary)
            Text("On-device model storage: \(ByteCountFormatter.string(fromByteCount: modelManager.totalBytesOnDisk, countStyle: .file))")
                .font(Omi.Font.footnote)
                .foregroundStyle(Omi.textSecondary)
            Spacer()
        }
        .padding(16)
        .glassCard(cornerRadius: Omi.Radius.lg)
    }
}

private struct ModelCard: View {
    let model: CatalogModel
    @EnvironmentObject private var modelManager: ModelManager

    private var state: ModelManager.ModelState { modelManager.state(of: model) }
    private var isActive: Bool { modelManager.activeModelID == model.id && installed }
    private var installed: Bool {
        switch state {
        case .installed, .ready, .loading: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.displayName)
                        .font(Omi.Font.headline)
                        .foregroundStyle(Omi.textPrimary)
                    Text(model.family)
                        .font(Omi.Font.footnote)
                        .foregroundStyle(Omi.textTertiary)
                }
                Spacer()
                if let badge = model.badge {
                    GlowChip(text: badge.rawValue, icon: badgeIcon(badge), tint: badgeTint(badge))
                }
            }

            Text(model.blurb)
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textSecondary)
                .lineSpacing(2)

            ChipFlow(spacing: 8) {
                GlowChip(text: model.parameters, icon: "memorychip", tint: MynaTheme.cyan)
                if model.backend == .appleFoundation {
                    GlowChip(text: "No download", icon: "checkmark.seal", tint: MynaTheme.mint)
                    GlowChip(text: "Works when locked", icon: "lock.fill", tint: MynaTheme.magenta)
                } else {
                    GlowChip(text: String(format: "%.1f GB download", model.downloadGB), icon: "arrow.down", tint: MynaTheme.mint)
                    GlowChip(text: String(format: "~%.1f GB RAM", model.peakRAMGB), icon: "gauge.with.needle", tint: MynaTheme.magenta)
                }
            }

            if !model.fitsThisDevice {
                Label("Built for iPhones with \(Int(model.minimumDeviceRAMGB)) GB of memory — this one may run out.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(MynaTheme.gold)
            }

            actionRow
        }
        .padding(Omi.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: Omi.Radius.lg)
        .overlay(alignment: .topTrailing) {
            if isActive {
                Image(systemName: "sparkle")
                    .foregroundStyle(MynaTheme.mint)
                    .padding(10)
                    .symbolEffect(.pulse)
            }
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        switch state {
        case .notInstalled:
            actionButton("Download to iPhone", icon: "arrow.down.circle.fill", gradient: true) {
                modelManager.downloadAndLoad(model)
            }

        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: fraction)
                    .tint(MynaTheme.cyan)
                Text("Summoning weights… \(Int(fraction * 100))%")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(MynaTheme.cyan)
            }

        case .loading:
            HStack(spacing: 8) {
                ProgressView().tint(MynaTheme.gold)
                Text("Waking the model…")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(MynaTheme.gold)
            }

        case .installed, .ready:
            HStack(spacing: 10) {
                if isActive {
                    GlowChip(text: "Active Scribe", icon: "checkmark.circle.fill", tint: MynaTheme.mint)
                } else {
                    actionButton("Activate", icon: "bolt.fill", gradient: false) {
                        modelManager.downloadAndLoad(model)
                    }
                }
                Spacer()
                if model.backend == .mlx {
                    Button(role: .destructive) {
                        modelManager.delete(model)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(Omi.danger)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(model.backend == .appleFoundation ? MynaTheme.gold : Omi.danger)
                    .lineLimit(3)
                actionButton(model.backend == .appleFoundation ? "Check Again" : "Retry", icon: "arrow.clockwise", gradient: false) {
                    modelManager.downloadAndLoad(model)
                }
            }
        }
    }

    /// Omi's compact pill buttons: primary (white) to download, secondary
    /// (`surface2`) for the rest.
    private func actionButton(_ title: String, icon: String, gradient: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
        }
        .buttonStyle(OmiButtonStyle(variant: gradient ? .primary : .secondary, compact: true, pill: true))
    }

    private func badgeIcon(_ badge: CatalogModel.Badge) -> String {
        switch badge {
        case .recommended: return "crown.fill"
        case .fastest: return "hare.fill"
        case .maxQuality: return "brain.fill"
        case .mostPowerful: return "bolt.horizontal.fill"
        case .builtIn: return "apple.logo"
        }
    }

    private func badgeTint(_ badge: CatalogModel.Badge) -> Color {
        switch badge {
        case .recommended: return MynaTheme.gold
        case .fastest: return MynaTheme.mint
        case .maxQuality: return MynaTheme.magenta
        case .mostPowerful: return MynaTheme.cyan
        case .builtIn: return MynaTheme.mint
        }
    }
}
