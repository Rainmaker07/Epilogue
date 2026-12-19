import SafariServices
import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var pin: PlexPin?
    @State private var showBrowser = false
    @State private var waiting = false
    @State private var manualToken = ""
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            BrandBackground()
            VStack(spacing: 24) {
                Spacer()
                AppMark(size: 112)
                VStack(spacing: 10) {
                    Text("Epilogue")
                        .font(.system(size: 46, weight: .bold, design: .serif))
                    Text("Your audiobooks, beautifully told.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(spacing: 16) {
                    Button {
                        Task { await startSignIn() }
                    } label: {
                        HStack {
                            if waiting { ProgressView().tint(.white) }
                            Text(waiting ? "Waiting for Plex…" : "Sign in with Plex")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(waiting)

                    DisclosureGroup("Use a Plex token instead") {
                        HStack {
                            SecureField("X-Plex-Token", text: $manualToken)
                                .textContentType(.password)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Continue") {
                                let token = manualToken.trimmingCharacters(in: .whitespacesAndNewlines)
                                Task { await model.signIn(token: token) }
                            }
                            .buttonStyle(.glass)
                            .disabled(manualToken.nonEmpty == nil)
                        }
                        .padding(.top, 8)
                    }
                    .font(.footnote)
                    .tint(Color.secondary)
                }
                .padding(20)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showBrowser, onDismiss: browserDismissed) {
            if let pin {
                SafariView(url: PlexTV.authURL(for: pin)).ignoresSafeArea()
            }
        }
    }

    private func startSignIn() async {
        waiting = true
        do {
            let newPin = try await PlexTV.createPin()
            pin = newPin
            showBrowser = true
            pollTask?.cancel()
            pollTask = Task { await poll(newPin) }
        } catch {
            waiting = false
            model.errorMessage = error.localizedDescription
        }
    }

    private func poll(_ pin: PlexPin) async {
        for _ in 0..<300 {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            if let checked = try? await PlexTV.checkPin(id: pin.id), let token = checked.authToken?.nonEmpty {
                showBrowser = false
                waiting = false
                await model.signIn(token: token)
                return
            }
        }
        waiting = false
    }

    private func browserDismissed() {
        // Give the last poll a moment to pick up a token, then stop waiting.
        Task {
            try? await Task.sleep(for: .seconds(4))
            if waiting {
                pollTask?.cancel()
                waiting = false
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
