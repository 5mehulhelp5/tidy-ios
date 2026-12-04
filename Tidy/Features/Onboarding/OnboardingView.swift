import SwiftUI

struct OnboardingView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScanStore.self) private var scanStore
    @State private var page = 0
    @State private var isRequesting = false

    private struct Page: Identifiable {
        let id: Int
        let systemImage: String
        let title: LocalizedStringKey
        let message: LocalizedStringKey
    }

    private let pages: [Page] = [
        Page(id: 0, systemImage: "sparkles",
             title: "Welcome to Tidy",
             message: "Free up space and keep your iPhone running smoothly, with clear numbers for everything we change."),
        Page(id: 1, systemImage: "square.on.square",
             title: "Find duplicates & clutter",
             message: "Tidy spots duplicate photos, similar shots, old screenshots and huge videos, then suggests the best copy to keep."),
        Page(id: 2, systemImage: "arrow.down.right.and.arrow.up.left",
             title: "Compress without the guesswork",
             message: "Shrink photos and videos while keeping their date, location and favorites. See the savings before you commit."),
        Page(id: 3, systemImage: "lock.shield",
             title: "Private by design",
             message: "Everything happens on your iPhone. No accounts, no uploads, no tracking. Deleted items go to Recently Deleted for 30 days."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(pages) { item in
                    VStack(spacing: 28) {
                        Spacer()
                        ZStack {
                            Circle()
                                .fill(Theme.brandGradient)
                                .frame(width: 170, height: 170)
                                .shadow(color: Theme.brandStart.opacity(0.35), radius: 30, y: 12)
                            Image(systemName: item.systemImage)
                                .font(.system(size: 72, weight: .semibold))
                                .foregroundStyle(.white)
                                .symbolEffect(.bounce, value: page == item.id)
                        }
                        VStack(spacing: 12) {
                            Text(item.title)
                                .font(.largeTitle.weight(.bold))
                                .multilineTextAlignment(.center)
                            Text(item.message)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }
                        Spacer()
                        Spacer()
                    }
                    .padding(.horizontal, 28)
                    .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            VStack(spacing: 12) {
                if page < pages.count - 1 {
                    PrimaryButton(title: "Continue", systemImage: "arrow.right") {
                        withAnimation { page += 1 }
                    }
                    Button("Skip") { finish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    PrimaryButton(title: "Allow Photo Access", systemImage: "photo.on.rectangle", isLoading: isRequesting) {
                        Task {
                            isRequesting = true
                            await scanStore.requestAccess()
                            isRequesting = false
                            finish()
                        }
                    }
                    Button("Not now") { finish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    private func finish() {
        settings.hasCompletedOnboarding = true
        if scanStore.hasPhotoAccess {
            scanStore.startScan(settings: settings)
        }
    }
}
