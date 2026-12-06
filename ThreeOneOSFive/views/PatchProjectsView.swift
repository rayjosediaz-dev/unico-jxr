import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum PatchPackagePickerPolicy {
    static let packageType = UTType(filenameExtension: "3105") ?? .data
    static let allowedContentTypes: [UTType] = [packageType, .data]
    static let copiesSelectedDocument = true
}

struct PatchProjectsView: View {
    let ghostTheme: Bool
    @Environment(\.appLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    @StateObject private var store = PatchProjectStore()
    @EnvironmentObject private var pantherSession: PantherSession
    @State private var countdownNow = Date()
    private let countdownTimer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    private var keyCountdown: String {
        if pantherSession.permanent { return "Acceso permanente" }
        guard let expires = pantherSession.expiresAt else { return "Verificando key..." }
        let remaining = max(0, expires.timeIntervalSince(countdownNow))
        let seconds = Int(remaining)
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let secs = seconds % 60
        let millis = Int((remaining - Double(seconds)) * 1000)
        return String(format: "%dd %02dh %02ds %03dms", days, hours, secs, millis)
    }
    @State private var showCreate = false
    @State private var showImporter = false
    @State private var searchText = ""
    @State private var busyPatchIDs: Set<UUID> = []
    @State private var patchActionMessage: String?
    @State private var patchRefreshToken = 0
    @State private var selectedExternalSection = "AIMBOT"
    @State private var hologramaBusy = false
    @State private var hologramaIsActive = false

    // Orden fijo de arriba hacia abajo, independiente del estado de activación.
    private func avatarRank(_ name: String) -> Int {
        switch name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "head avatar": return 0
        case "cuello avatar": return 1
        case "pecho avatar": return 2
        case "sintura avatar": return 3
        default: return 4
        }
    }

    private var orderedAvatarItems: [PatchLibraryItem] {
        store.items.filter { item in
            let name = item.project?.name ?? item.packageURL.deletingPathExtension().lastPathComponent
            return avatarRank(name) < 4
        }.sorted { left, right in
            let a = left.project?.name ?? left.packageURL.deletingPathExtension().lastPathComponent
            let b = right.project?.name ?? right.packageURL.deletingPathExtension().lastPathComponent
            if avatarRank(a) != avatarRank(b) { return avatarRank(a) < avatarRank(b) }
            return left.id.uuidString < right.id.uuidString
        }
    }

    private var orderedPublishedPatches: [PantherPatch] {
        pantherSession.publishedPatches.sorted { left, right in
            let a = avatarRank(left.name)
            let b = avatarRank(right.name)
            if a != b { return a < b }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return left.id < right.id
        }
    }

    private var filteredItems: [PatchLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.items }
        return store.items.filter { item in
            if item.packageURL.lastPathComponent.localizedCaseInsensitiveContains(query) {
                return true
            }
            guard let project = item.project else { return false }
            return project.name.localizedCaseInsensitiveContains(query)
                || project.allBundleIdentifiers.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
                || project.directories.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                }
                || project.rules.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                        || $0.replacementFilename.localizedCaseInsensitiveContains(query)
                }
        }
    }

    init(ghostTheme: Bool = true) {
        self.ghostTheme = true // Pantalla neon para todas las entradas de Patches
#if targetEnvironment(simulator)
        _showCreate = State(
            initialValue: ProcessInfo.processInfo.arguments.contains("--simulate-patch-editor")
        )
#endif
    }

    var body: some View {
        NavigationStack {
            if ghostTheme {
                neonPatchScreen
                .ignoresSafeArea(.container, edges: .all)
            } else {
            VStack(spacing: 0) {
                AppSearchField(
                    text: $searchText,
                    prompt: language.text("patch.search"),
                    clearLabel: language.text("common.clear")
                )
                Divider()
                List {
                    if store.items.isEmpty && !store.isBusy {
                        emptyState
                            .listRowSeparator(.hidden)
                    } else if filteredItems.isEmpty && !store.isBusy {
                        searchEmptyState
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(filteredItems) { item in
                            itemRow(item)
                        }
                        .onDelete { offsets in
                            offsets.map { filteredItems[$0] }.forEach(store.delete)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(ghostTheme ? .hidden : .visible)
                .background(ghostTheme ? Color.black.opacity(0.38) : Color.clear)
            }
            .background {
                if ghostTheme {
                    GeometryReader { geometry in
                        Image("GhostPatchesBackground")
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .overlay(Color.black.opacity(0.28))
                    }
                    .ignoresSafeArea()
                }
            }
            .navigationTitle(language.text("patch.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showCreate = true
                        } label: {
                            Label(language.text("patch.new"), systemImage: "doc.badge.plus")
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Label(language.text("patch.import"), systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        if store.isBusy {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(store.isBusy)
                    .accessibilityLabel(language.text("patch.add"))
                }
            }
            .sheet(isPresented: $showImporter) {
                FileDocumentPicker(
                    allowedContentTypes: PatchPackagePickerPolicy.allowedContentTypes,
                    copiesSelectedDocument: PatchPackagePickerPolicy.copiesSelectedDocument,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showImporter = false
                        if case .success(let urls) = result, let url = urls.first {
                            store.importPackage(at: url)
                        }
                    },
                    onCancel: {
                        showImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCreate) {
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false
                ) { project, password in
                    store.create(project: project, password: password)
                }
            }
            .sheet(item: $draftCoordinator.request) { request in
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false,
                    initialDraft: request.draft
                ) { project, password in
                    store.create(project: project, password: password)
                    draftCoordinator.clear()
                }
            }
            .sheet(item: $store.passwordRequest, onDismiss: store.cancelUnlock) { _ in
                PatchUnlockView(store: store)
            }
            .alert(item: $store.alert) { alert in
                Alert(
                    title: Text(language.text(alert.titleKey)),
                    message: Text(alert.message(language: language)),
                    dismissButton: .default(Text(language.text("common.ok")))
                )
            }
            .onAppear {
                consumeExternalImport()
                Task { await pantherSession.refreshCatalog() }
            }
            .onChange(of: draftCoordinator.importRequest?.id) { _ in
                consumeExternalImport()
            }
            } // original project interface
        }
    }


    private var neonPatchScreen: some View {
        GeometryReader { geometry in
            neonPatchLayout(geometry: geometry)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .all)
        .task {
            while !Task.isCancelled {
                await pantherSession.refreshCatalog()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .onReceive(countdownTimer) { now in
            countdownNow = now
            pantherSession.checkExpiry()
        }
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .background(Color.black.ignoresSafeArea())
        .alert("Panther iOS", isPresented: Binding(
            get: { patchActionMessage != nil },
            set: { if !$0 { patchActionMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) { patchActionMessage = nil }
        } message: {
            Text(patchActionMessage ?? "")
        }
        .onAppear {
            consumeExternalImport()
            importBundledPatchesIfNeeded()
            refreshHologramaStatus()
        }
        .sheet(item: $store.passwordRequest, onDismiss: store.cancelUnlock) { _ in PatchUnlockView(store: store) }
        .alert(item: $store.alert) { alert in
            Alert(title: Text(language.text(alert.titleKey)), message: Text(alert.message(language: language)), dismissButton: .default(Text(language.text("common.ok"))))
        }
    }

    private func neonPatchLayout(geometry: GeometryProxy) -> some View {
        return ZStack {
            Color.black
            animatedPatchBackground(width: geometry.size.width)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 24, weight: .bold))
                    Text("CJNG · MENÚ DE PARCHES")
                        .font(.system(size: 23, weight: .heavy, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(.white)
                .padding(.top, 26)
                Text("Parches y paquetes disponibles")
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.top, 8)
                    .padding(.bottom, 24)

                HStack(spacing: 12) {
                    externalSectionButton("AIMBOT")
                    externalSectionButton("TEXTURAS")
                }
                .padding(.bottom, 16)

                if selectedExternalSection == "AIMBOT" {
                    VStack(spacing: 12) {
                        ForEach(["Pecho Avatar", "Head Avatar", "Cuello Avatar", "Sintura Avatar"], id: \.self) { name in
                            avatarSlot(name)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("HOLOGRAMA ARMA")
                            .font(.system(size: 15, weight: .heavy, design: .rounded))
                            .tracking(1.4)
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 4)

                        hologramaAzulAvatarSlot
                    }
                }
                Spacer(minLength: 16)
                HStack(spacing: 10) {
                    Button {
                        PantherFeedbackAudio.play("welcome_baby")
                        pantherSession.signOut()
                    } label: {
                        Label("Cerrar sesión", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 54)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.24), lineWidth: 1))
                    }
                    Button(action: openFreeFire) {
                        Label("Abrir Free Fire", systemImage: "gamecontroller.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 54)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.24), lineWidth: 1))
                    }
                }
                .padding(.bottom, 26)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 560, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .statusBarHidden(true)
    }

    private func openFreeFire() {
        // This scheme is a candidate only: Garena has not publicly confirmed it.
        // iOS can open the game only when its installed version registers the scheme.
        guard let gameURL = URL(string: "freefire://") else {
            patchActionMessage = "No hay un enlace válido para abrir Free Fire."
            return
        }
        UIApplication.shared.open(gameURL, options: [:]) { didOpen in
            guard !didOpen else { return }
            DispatchQueue.main.async {
                patchActionMessage = "No se pudo abrir Free Fire directamente. Comprueba que el juego normal esté instalado y que admita el enlace de apertura."
            }
        }
    }

    private func animatedPatchBackground(width: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Image("CJNGBackground")
                .resizable()
                .scaledToFit()
                .frame(width: 390, height: 844)
                .clipped()
        }
    }

    private var countdownLabel: some View {
        HStack(spacing: 9) {
            Image(systemName: "key.fill")
                .font(.system(size: 22)).foregroundStyle(.cyan)
            Text("Key activa")
                .font(.system(size: 14, weight: .bold))
            Rectangle().fill(Color.cyan.opacity(0.7)).frame(width: 1, height: 42)
            Image(systemName: "calendar")
                .font(.system(size: 21)).foregroundStyle(.cyan)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Tiempo restante:").font(.system(size: 13, weight: .bold))
                Text(keyCountdown)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 66)
        .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.cyan, lineWidth: 1.5))
    }

    private var onlineCatalogHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 32)).foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text("CATÁLOGO EN LÍNEA")
                    .font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                Text("Patches actualizados en tiempo real")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
            Button { Task { await pantherSession.refreshCatalog() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(.cyan)
                    .frame(width: 48, height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.cyan, lineWidth: 2))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 74)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.cyan, lineWidth: 2))
        .shadow(color: .cyan.opacity(0.4), radius: 6)
    }


    private func externalSectionButton(_ title: String) -> some View {
        let selected = selectedExternalSection == title
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedExternalSection = title
            }
        } label: {
            Text(title)
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(selected ? Color.white : Color.cyan)
                .frame(maxWidth: .infinity)
                .frame(height: 62)
                .background(selected ? Color.cyan.opacity(0.88) : Color.black.opacity(0.30), in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.white.opacity(0.35) : Color.white.opacity(0.24), lineWidth: 1.4))
        }
        .buttonStyle(.plain)
    }

    private var hologramaAzulAvatarSlot: some View {
        Button(action: toggleHologramaAzulAvatar) {
            HStack(spacing: 14) {
                Image(systemName: hologramaBusy ? "hourglass" : "sparkles")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(.cyan)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(hologramaBusy ? "APLICANDO PAQUETE..." : "HOLOGRAMA AZUL AVATAR")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(hologramaIsActive ? "Aplicado · Toca para desactivar" : "Toca para aplicar el paquete .3105")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                }
                Spacer(minLength: 4)
                if hologramaBusy {
                    ProgressView().tint(.cyan).frame(width: 54)
                } else {
                    ZStack(alignment: hologramaIsActive ? .trailing : .leading) {
                        Capsule().fill(hologramaIsActive ? Color.cyan : Color(white: 0.30)).frame(width: 54, height: 32)
                        Circle().fill(.white).frame(width: 26, height: 26).padding(.horizontal, 3)
                    }
                    .frame(width: 54, height: 32)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 84)
            .background(Color(white: 0.105).opacity(0.96), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.cyan.opacity(0.55), lineWidth: 1.2))
        }
        .buttonStyle(.plain)
        .disabled(hologramaBusy)
    }

    private func hologramaPackageURL() -> URL? {
        // The bundled package is stored under ProtectedPackages in the app bundle.
        Bundle.main.url(
            forResource: "Holograma Vip Jere Store",
            withExtension: "3105",
            subdirectory: "ProtectedPackages"
        )
    }

    private func refreshHologramaStatus() {
        guard let url = hologramaPackageURL(),
              let data = try? PatchProjectLibrary.readPackage(at: url),
              let summary = try? PatchPackageCodec.inspect(data) else { return }
        hologramaIsActive = DevicePatchService.latestReceipt(projectID: summary.packageID) != nil
    }

    private func toggleHologramaAzulAvatar() {
        guard !hologramaBusy else { return }
        guard let packageURL = hologramaPackageURL() else {
            patchActionMessage = "No se encontró Holograma Vip Jere Store.3105 dentro de la app."
            return
        }
        hologramaBusy = true
        Task.detached(priority: .userInitiated) {
            do {
                let data = try PatchProjectLibrary.readPackage(at: packageURL)
                let decoded = try PatchPackageCodec.decode(data, password: nil)
                let receipt = DevicePatchService.latestReceipt(projectID: decoded.project.id)
                if let receipt {
                    try DevicePatchService.restore(receipt: receipt)
                } else {
                    _ = try DevicePatchService.apply(project: decoded.project)
                }
                await MainActor.run {
                    hologramaIsActive = (receipt == nil)
                    hologramaBusy = false
                    PantherFeedbackAudio.play(receipt == nil ? "opcion_activada" : "opcion_desactivada")
                    patchRefreshToken += 1
                }
            } catch {
                await MainActor.run {
                    hologramaBusy = false
                    hologramaIsActive = false
                    patchActionMessage = "No se pudo aplicar Holograma Azul Avatar: \(error.localizedDescription)"
                }
            }
        }
    }

    private func avatarSlot(_ name: String) -> some View {
        let item = orderedAvatarItems.first {
            ($0.project?.name ?? $0.packageURL.deletingPathExtension().lastPathComponent)
                .caseInsensitiveCompare(name) == .orderedSame
        }
        let active = item.map { DevicePatchService.latestReceipt(projectID: $0.id) != nil } ?? false
        let busy = item.map { busyPatchIDs.contains($0.id) } ?? false
        return Button {
            if let item = item { togglePatch(item) }
            else { patchActionMessage = "El paquete \(name).3105 todavía no está disponible." }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "scope")
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name.uppercased())
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text("Pacote .3105 · Recurso integrado")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if busy {
                    ProgressView().tint(.white).frame(width: 54)
                } else {
                    ZStack(alignment: active ? .trailing : .leading) {
                        Capsule().fill(Color(white: 0.30)).frame(width: 54, height: 32)
                        Circle().fill(.white).frame(width: 26, height: 26).padding(.horizontal, 3)
                    }
                    .frame(width: 54, height: 32)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity).frame(height: 84)
            .background(Color(white: 0.105).opacity(0.96), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.09), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func importBundledPatchesIfNeeded() {
        PantherBundledPackages.installIfNeeded()
        store.reload()
    }

    private func togglePatch(_ item: PatchLibraryItem) {
        guard !busyPatchIDs.contains(item.id) else { return }
        let currentReceipt = DevicePatchService.latestReceipt(projectID: item.id)
        guard currentReceipt != nil || item.project != nil else {
            patchActionMessage = "El paquete no contiene un proyecto válido para aplicar."
            return
        }
        busyPatchIDs.insert(item.id)
        Task.detached(priority: .userInitiated) {
            do {
                if let receipt = currentReceipt {
                    try DevicePatchService.restore(receipt: receipt)
                } else if let project = item.project {
                    let prepared = item.summary.schemaVersion >= 2
                        ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                        : project
                    _ = try DevicePatchService.apply(project: prepared)
                }
                await MainActor.run {
                    PantherFeedbackAudio.play(currentReceipt != nil ? "opcion_desactivada" : "opcion_activada")
                    store.reload()
                    busyPatchIDs.remove(item.id)
                    patchRefreshToken += 1
                }
            } catch {
                await MainActor.run {
                    busyPatchIDs.remove(item.id)
                    patchActionMessage = "No se pudo completar la operación: \(error.localizedDescription)"
                }
            }
        }
    }

    private func consumeExternalImport() {
        guard let request = draftCoordinator.importRequest else { return }
        draftCoordinator.clearImport()
        store.importPackage(from: request.source)
    }

    @ViewBuilder
    private func itemRow(_ item: PatchLibraryItem) -> some View {
        if item.isLocked {
            Button { store.requestUnlock(for: item) } label: {
                PatchProjectRow(item: item, language: language)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                PatchProjectDetailView(store: store, projectID: item.id)
            } label: {
                PatchProjectRow(item: item, language: language)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(AppTheme.accent)
            Text(language.text("patch.empty_title"))
                .font(.headline)
            Text(language.text("patch.empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(language.text("patch.new")) { showCreate = true }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("patch.search_empty"))
                .font(.headline)
            Text(language.text("patch.search_empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }
}

private struct PatchProjectRow: View {
    let item: PatchLibraryItem
    let language: AppLanguage

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: item.isLocked ? "lock.doc.fill" : "shippingbox.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project?.name ?? language.text("patch.locked_project"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(item.isLocked
                     ? language.text("patch.tap_to_unlock")
                     : language.text(
                        item.summary.schemaVersion >= 2 ? "patch.workspace_items_count" : "patch.rules_count",
                        Int64((item.project?.rules.count ?? 0) + (item.project?.directories.count ?? 0))
                     ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if item.summary.isPasswordProtected {
                Image(systemName: "key.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(language.text("patch.password_protected"))
            }
        }
        .padding(.vertical, 4)
    }
}

private struct PatchUnlockView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PatchProjectStore
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(language.text("patch.password"), text: $password)
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit(unlock)
                        .onChange(of: password) { _ in
                            store.clearUnlockError()
                        }
                    if let errorKey = store.unlockErrorKey {
                        Text(language.text(errorKey))
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text(language.text("patch.password_once_message"))
                }
            }
            .navigationTitle(language.text("patch.unlock"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.unlock"), action: unlock)
                        .disabled(password.isEmpty || store.isBusy)
                }
            }
        }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        store.unlock(password: password)
    }
}

private struct PatchProjectDetailView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: PatchProjectStore
    let projectID: UUID
    @State private var showEditor = false
    @State private var editingRule: PatchRule?
    @State private var showApplyConfirmation = false
    @State private var showRestoreConfirmation = false
    @State private var isWorking = false
    @State private var actionAlert: PatchStoreAlert?
    @State private var shareRequest: PatchShareRequest?

    private var item: PatchLibraryItem? {
        store.items.first(where: { $0.id == projectID })
    }

    private var receipt: PatchTransactionReceipt? {
        DevicePatchService.latestReceipt(projectID: projectID)
    }

    private var isWorkspaceProject: Bool {
        (item?.summary.schemaVersion ?? 1) >= 2
    }

    var body: some View {
        List {
            if let item, let project = item.project {
                if isWorkspaceProject {
                    Section {
                        ForEach(project.allBundleIdentifiers, id: \.self) { bundleID in
                            Label {
                                Text(bundleID)
                                    .font(.subheadline.monospaced())
                            } icon: {
                                Image(systemName: "app.dashed")
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }
                        LabeledContent(language.text("patch.files")) {
                            Text("\(project.rules.count)")
                        }
                        LabeledContent(language.text("patch.folders")) {
                            Text("\(project.directories.count)")
                        }
                        if let workspaceURL = item.workspaceURL {
                            NavigationLink {
                                FileBrowserView(
                                    containerPath: workspaceURL.path,
                                    title: project.name,
                                    bundleID: nil
                                )
                            } label: {
                                Label(
                                    language.text("patch.open_workspace"),
                                    systemImage: "folder"
                                )
                            }
                        }
                    } header: {
                        Text(language.text("patch.workspace"))
                    } footer: {
                        Text(language.text("patch.workspace_detail_footer"))
                    }
                } else {
                    Section {
                        ForEach(project.rules) { rule in
                            Button {
                                editingRule = rule
                            } label: {
                                HStack(spacing: 10) {
                                    ruleSummary(rule)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(language.text("patch.edit_rule_hint"))
                        }
                    } header: {
                        Text(language.text("patch.rules"))
                    } footer: {
                        Text(language.text("patch.legacy_footer"))
                    }
                }

                Section(language.text("patch.password")) {
                    HStack(spacing: 12) {
                        Image(systemName: item.summary.isPasswordProtected ? "lock.fill" : "lock.open")
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 24)
                        Text(language.text(item.summary.isPasswordProtected
                            ? "patch.password_locked"
                            : "patch.no_password"))
                            .font(.subheadline)
                    }
                }

                Section {
                    Button {
                        showApplyConfirmation = true
                    } label: {
                        actionLabel("patch.apply", systemImage: "checkmark.shield.fill")
                    }
                    .disabled(isWorking)

                    if receipt != nil {
                        Button(role: .destructive) {
                            showRestoreConfirmation = true
                        } label: {
                            actionLabel("patch.restore", systemImage: "arrow.uturn.backward.circle")
                        }
                        .disabled(isWorking)
                    }

                    Button(action: prepareExport) {
                        actionLabel("patch.export", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isWorking)
                } footer: {
                    Text(language.text("patch.apply_footer"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(item?.project?.name ?? language.text("patch.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isWorking {
                    ProgressView()
                } else if !isWorkspaceProject {
                    Button(language.text("patch.edit")) { showEditor = true }
                        .disabled(item?.project == nil)
                }
            }
        }
        .sheet(isPresented: $showEditor) {
            if let item, let project = item.project {
                PatchProjectEditorView(
                    existingProject: project,
                    passwordIsProtected: item.summary.isPasswordProtected
                ) { updatedProject, _ in
                    store.update(project: updatedProject)
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            PatchRuleEditorView(rule: rule) { updatedRule in
                updateRule(updatedRule)
            }
        }
        .confirmationDialog(
            language.text("patch.apply_confirm_title"),
            isPresented: $showApplyConfirmation,
            titleVisibility: .visible
        ) {
            Button(language.text("patch.apply")) { apply() }
            Button(language.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("patch.apply_confirm_message"))
        }
        .confirmationDialog(
            language.text("patch.restore_confirm_title"),
            isPresented: $showRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button(language.text("patch.restore"), role: .destructive) { restore() }
            Button(language.text("common.cancel"), role: .cancel) {}
        }
        .alert(item: $actionAlert) { alert in
            Alert(
                title: Text(language.text(alert.titleKey)),
                message: Text(alert.message(language: language)),
                dismissButton: .default(Text(language.text("common.ok")))
            )
        }
        .sheet(item: $shareRequest) { request in
            PatchActivityView(items: [request.url])
                .ignoresSafeArea()
        }
    }

    private func actionLabel(_ key: String, systemImage: String) -> some View {
        Label(language.text(key), systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ruleSummary(_ rule: PatchRule) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(rule.bundleID)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(rule.relativePath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Label(rule.replacementFilename, systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(AppTheme.accent)
        }
        .padding(.vertical, 3)
    }

    private func updateRule(_ updatedRule: PatchRule) {
        guard var project = item?.project,
              let index = project.rules.firstIndex(where: { $0.id == updatedRule.id }) else {
            return
        }
        project.rules[index] = updatedRule
        project.updatedAt = Date()
        do {
            try PatchPackageCodec.validate(project)
            store.update(project: project)
        } catch let error as PatchPackageError {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: error.localizationKey,
                messageArgument: error.localizationArgument
            )
        } catch {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: "patch.error.invalid_project"
            )
        }
    }

    private func apply() {
        guard let item, let baseProject = item.project else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                let project = item.summary.schemaVersion >= 2
                    ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                    : baseProject
                _ = try DevicePatchService.apply(project: project)
                await MainActor.run {
                    store.reload()
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.applied_message")
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.apply")
                }
            }
        }
    }

    private func prepareExport() {
        guard let item else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                if item.summary.schemaVersion >= 2 {
                    _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                }
                await MainActor.run {
                    store.reload()
                    isWorking = false
                    shareRequest = PatchShareRequest(url: item.packageURL)
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.invalid_project"
                    )
                }
            }
        }
    }

    private func restore() {
        guard let receipt else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                try DevicePatchService.restore(receipt: receipt)
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.restored_message")
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.restore")
                }
            }
        }
    }
}

private struct PatchShareRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct PatchActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}
