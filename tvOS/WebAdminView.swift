import CoreImage.CIFilterBuiltins
import SwiftUI

struct WebAdminView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var admin: WebAdmin

    init(library: Library) { _admin = State(initialValue: WebAdmin(library: library)) }

    var body: some View {
        VStack(spacing: 40) {
            Text("Manage Servers from a Computer or Phone").font(.title2).bold()
            if let problem = admin.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                Button("Try Again") { admin.start() }
            } else if let address = admin.address {
                HStack(spacing: 80) {
                    if let code = Self.qrCode(address) {
                        Image(decorative: code, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 300, height: 300)
                            .padding(20)
                            .background(.white, in: RoundedRectangle(cornerRadius: 20))
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("1. Open this address in a browser on the same network")
                            .foregroundStyle(.secondary)
                        Text(address).font(.title3).bold().monospaced()
                        Text("2. Enter this code").foregroundStyle(.secondary).padding(.top, 24)
                        Text(admin.pin).font(.system(size: 90, weight: .bold, design: .monospaced))
                    }
                }
                Label(admin.isConnected ? "A browser is connected" : "Waiting for a browser…",
                      systemImage: admin.isConnected ? "checkmark.circle.fill" : "wifi")
                    .foregroundStyle(admin.isConnected ? .green : .secondary)
            } else {
                ProgressView()
            }
            Text("Keep this screen open while you make changes. The page stops working when you close it.\nThe connection isn't encrypted, so use it only on a network you trust.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true   // the screen saver would stop the page
            admin.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            admin.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: admin.stop()   // tvOS closes the connection anyway
            case .active: if admin.address == nil { admin.start() }
            default: break
            }
        }
    }

    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}
