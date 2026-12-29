/*
 * WeBoss Project (C) 2026
 * Licensed under GPL-3.0 | See git history for contributors
 */

import Foundation
import PhotosUI
import SwiftUI
import UIKit

@MainActor
struct WeBossFriendsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var account: String?
    @State private var access: String?
    @State private var overview: WeBossFriendsAPI.Overview?
    @State private var lookup: WeBossFriendsAPI.Profile?
    @State private var detail: Detail?
    @State private var pendingRemoval: WeBossFriendsAPI.Profile?
    @State private var displayName = ""
    @State private var friendID = ""
    @State private var accessCode = ""
    @State private var errorMessage: String?
    @State private var feedback: String?
    @State private var busy = true
    @State private var pickingAvatar = false
    @State private var playlistSettings: PlaylistSettings?

    private let api = WeBossFriendsAPI.shared
    private let accent = Color(hue: 0.72, saturation: 0.45, brightness: 1)

    var body: some View {
        NavigationView {
            List {
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }
                if let feedback {
                    Section {
                        Text(feedback).foregroundStyle(accent)
                    }
                }
                if !api.configured {
                    Section {
                        Text("Amigos aún no está configurado en esta versión.")
                    }
                } else if busy && overview == nil && access == nil {
                    Section {
                        ProgressView("Cargando Amigos")
                    }
                } else if account == nil {
                    signInSection
                } else if access == "admitted" {
                    if let overview {
                        profileSection(overview.me)
                        if let me = overview.me {
                            privacySection(me)
                            lookupSection(me)
                            requestsSection(overview)
                            friendsSection(overview.friends)
                            if !overview.roomInvites.isEmpty {
                                roomsSection(overview.roomInvites)
                            }
                        }
                    }
                    accountSection
                } else if let access {
                    accessSection(access)
                    accountSection
                } else {
                    accountSection
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Amigos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if busy { ProgressView() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .tint(accent)
        .task {
            defer { busy = false }
            guard api.configured else { return }
            do {
                account = try api.restore()
                try await refresh()
            } catch {
                show(error)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active && account != nil && !busy {
                perform { try await refresh() }
            }
        }
        .confirmationDialog(
            "¿Eliminar a este amigo?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            presenting: pendingRemoval
        ) { friend in
            Button("Eliminar a \(friend.name)", role: .destructive) {
                changeRelationship("remove", id: friend.id)
            }
        } message: { friend in
            Text("Dejarás de compartir tu actividad con \(friend.name) a través de Amigos.")
        }
        .sheet(item: $detail) { item in
            WeBossFriendDetailView(detail: item, api: api) { notice in
                perform {
                    try await refresh()
                    feedback = notice
                }
            }
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .sheet(isPresented: $pickingAvatar) {
            WeBossFriendPhotoPicker { result in
                pickingAvatar = false
                switch result {
                case .success(let image):
                    if let image { saveAvatar(image) }
                case .failure(let error):
                    show(error)
                }
            }
            .ignoresSafeArea()
        }
    }

    private var signInSection: some View {
        Section {
            Text("Conecta tu cuenta para añadir amigos, compartir actividad y ver sus listas.")
            Button {
                perform {
                    account = try await api.signIn()
                    try await refresh()
                }
            } label: {
                Label("Continuar con Google", systemImage: "person.crop.circle")
            }
            .disabled(busy)
        }
    }

    private func accessSection(_ access: String) -> some View {
        Section("Acceso a Amigos") {
            Text(accessDescription(access))
            if access == "none" {
                Button("Solicitar acceso") {
                    perform {
                        try await api.mutate("access_request")
                        try await refresh()
                    }
                }
                .disabled(busy)
            }
            TextField("Código de 6 dígitos", text: $accessCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .onChange(of: accessCode) { value in
                    let filtered = Self.digits(value, max: 6)
                    if filtered != value { accessCode = filtered }
                }
            Button("Canjear código") {
                perform {
                    let result = try await api.action(
                        "access_redeem", payload: ["code": accessCode], as: AccessRedemption.self
                    )
                    if let reason = result.error {
                        throw WeBossFriendUIError(code: reason)
                    }
                    accessCode = ""
                    try await refresh()
                }
            }
            .disabled(busy || accessCode.count != 6)
        }
    }

    private func profileSection(_ me: WeBossFriendsAPI.Profile?) -> some View {
        Section("Tu perfil") {
            if let me {
                profileRow(me, showActivity: false)
                HStack {
                    Text("ID de amigo")
                    Spacer()
                    Button {
                        copy(me.id, message: "ID copiado.")
                    } label: {
                        Label(me.id, systemImage: "doc.on.doc")
                            .monospacedDigit()
                    }
                }
                Button("Cambiar foto") { pickingAvatar = true }
                    .disabled(busy)
                if me.avatarRevision != nil {
                    Button("Quitar foto", role: .destructive) { saveAvatar(nil) }
                        .disabled(busy)
                }
            }
            TextField("Nombre visible", text: $displayName)
                .textContentType(.nickname)
                .onChange(of: displayName) { value in
                    if value.count > 40 { displayName = String(value.prefix(40)) }
                }
            Button("Guardar perfil") {
                perform {
                    let saved = try await api.action(
                        "save_profile",
                        payload: ["name": displayName.trimmingCharacters(in: .whitespacesAndNewlines)],
                        as: WeBossFriendsAPI.Profile.self
                    )
                    displayName = saved.name
                    try await refresh()
                    feedback = "Perfil guardado."
                }
            }
            .disabled(busy || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Preparar mi Wrapped") { detail = .wrappedPreview }
                .disabled(busy || me == nil)
        }
    }

    private func privacySection(_ me: WeBossFriendsAPI.Profile) -> some View {
        Section("Privacidad") {
            if me.wrappedSaved == true {
                Toggle("Compartir mi Wrapped", isOn: privacyBinding(
                    "wrappedVisible", current: me.wrappedVisible
                ))
                .disabled(busy)
            }
            Toggle("Compartir lo que escucho", isOn: privacyBinding(
                "liveTrackVisible", current: me.liveTrackVisible ?? false
            ))
            .disabled(busy)
            if let playlistSettings {
                Toggle("Mostrar mis listas compartidas", isOn: Binding(
                    get: { playlistSettings.visible },
                    set: { visible in
                        perform {
                            try await api.mutate("playlists_visibility", payload: ["visible": visible])
                            try await loadPlaylistSettings()
                        }
                    }
                ))
                .disabled(busy)
                Button("Compartir una lista local") { detail = .localPlaylists }
                    .disabled(busy)
                ForEach(playlistSettings.published) { playlist in
                    HStack {
                        Text(playlist.name)
                        Spacer()
                        Button("Retirar", role: .destructive) {
                            perform {
                                try await api.mutate("playlist_unpublish", payload: ["sourceId": playlist.sourceId])
                                try await loadPlaylistSettings()
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                    }
                }
            }
        }
    }

    private func lookupSection(_ me: WeBossFriendsAPI.Profile) -> some View {
        Section("Añadir amigo") {
            TextField("ID de 10 dígitos", text: $friendID)
                .keyboardType(.numberPad)
                .onChange(of: friendID) { value in
                    let filtered = Self.digits(value, max: 10)
                    if value != filtered { friendID = filtered }
                    if lookup?.id != filtered { lookup = nil }
                }
            Button("Buscar") {
                let requestedID = friendID
                perform {
                    let profile = try await api.action("profile", payload: ["id": requestedID],
                                                       as: WeBossFriendsAPI.Profile?.self)
                    if friendID == requestedID {
                        lookup = profile
                        if profile == nil { feedback = "No se encontró ese ID." }
                    }
                }
            }
            .disabled(busy || friendID.count != 10 || friendID.first == "0" || friendID == me.id)
            if let lookup {
                profileRow(lookup, showActivity: false)
                if overview?.friends.contains(where: { $0.id == lookup.id }) == true {
                    Text("Ya sois amigos.").foregroundStyle(.secondary)
                } else if overview?.incoming.contains(where: { $0.id == lookup.id }) == true {
                    Button("Aceptar solicitud") { changeRelationship("accept", id: lookup.id) }
                        .disabled(busy)
                } else if overview?.outgoing.contains(where: { $0.id == lookup.id }) == true {
                    Button("Cancelar solicitud", role: .destructive) {
                        changeRelationship("cancel", id: lookup.id)
                    }.disabled(busy)
                } else {
                    Button("Enviar solicitud") { changeRelationship("request", id: lookup.id) }
                        .disabled(busy)
                }
            }
        }
    }

    private func requestsSection(_ overview: WeBossFriendsAPI.Overview) -> some View {
        Section("Solicitudes") {
            if overview.incoming.isEmpty && overview.outgoing.isEmpty {
                Text("Sin solicitudes pendientes.").foregroundStyle(.secondary)
            }
            ForEach(overview.incoming) { friend in
                VStack(alignment: .leading, spacing: 8) {
                    profileRow(friend, showActivity: false)
                    HStack {
                        Button("Aceptar") { changeRelationship("accept", id: friend.id) }
                        Button("Rechazar", role: .destructive) {
                            changeRelationship("reject", id: friend.id)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                }
                .padding(.vertical, 4)
            }
            ForEach(overview.outgoing) { friend in
                VStack(alignment: .leading, spacing: 8) {
                    profileRow(friend, showActivity: false)
                    Button("Cancelar solicitud", role: .destructive) {
                        changeRelationship("cancel", id: friend.id)
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func friendsSection(_ friends: [WeBossFriendsAPI.Profile]) -> some View {
        Section("Tus amigos") {
            if friends.isEmpty {
                Text("Aquí aparecerán tus amigos cuando acepten tu solicitud.")
                    .foregroundStyle(.secondary)
            }
            ForEach(friends) { friend in
                HStack {
                    profileRow(friend)
                    Spacer()
                    Menu {
                        Button {
                            detail = .playlists(friend)
                        } label: {
                            Label("Ver listas", systemImage: "music.note.list")
                        }
                        if friend.wrappedVisible {
                            Button {
                                detail = .wrapped(friend)
                            } label: {
                                Label("Ver Wrapped", systemImage: "chart.bar")
                            }
                        }
                        Button {
                            inviteToRoom(friend.id)
                        } label: {
                            Label("Invitar a escuchar juntos", systemImage: "headphones")
                        }
                        Button(role: .destructive) {
                            pendingRemoval = friend
                        } label: {
                            Label("Eliminar amigo", systemImage: "person.crop.circle.badge.minus")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .padding(.leading, 6)
                    }
                    .accessibilityLabel("Opciones para \(friend.name)")
                    .disabled(busy)
                }
            }
        }
    }

    private func roomsSection(_ invites: [WeBossFriendsAPI.RoomInvite]) -> some View {
        Section("Invitaciones a salas") {
            ForEach(invites) { invite in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(invite.from.name) te invita a escuchar juntos.")
                    Button("Unirme a la sala") {
                        guard let name = overview?.me?.name else { return }
                        perform {
                            _ = try await WeBossMedia.request("join", [
                                "roomCode": invite.roomCode,
                                "serverUrl": invite.serverUrl,
                                "name": name
                            ])
                            feedback = "Solicitud enviada. Consulta el estado en Escuchar juntos."
                        }
                    }
                    Button("Copiar código de sala") {
                        copy(invite.roomCode, message: "Código copiado. Pégalo en Escuchar juntos.")
                    }
                    Button("Descartar invitación", role: .destructive) {
                        changeRelationship("dismiss_room", id: invite.id)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
            }
        }
    }

    private var accountSection: some View {
        Section {
            Button("Actualizar") { perform { try await refresh() } }
                .disabled(busy)
            Button("Cerrar sesión", role: .destructive) {
                perform {
                    do {
                        try await api.signOut()
                    } catch {
                        account = try? api.restore()
                        if account == nil { clearSession() }
                        throw error
                    }
                    clearSession()
                }
            }
            .disabled(busy)
        }
    }

    private func profileRow(_ profile: WeBossFriendsAPI.Profile, showActivity: Bool = true) -> some View {
        HStack(spacing: 10) {
            WeBossFriendAvatar(profile: profile, api: api)
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.headline)
                if showActivity {
                    if let track = profile.track {
                        Text("\(track.title) · \(track.artist)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if profile.online {
                        Text("En línea")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func privacyBinding(_ key: String, current: Bool) -> Binding<Bool> {
        Binding(
            get: { current },
            set: { newValue in
                perform {
                    try await api.mutate("save_privacy", payload: [key: newValue])
                    try await refresh()
                }
            }
        )
    }

    private func saveAvatar(_ image: Data?) {
        perform {
            let payload: [String: Any] = ["image": image.map { $0.base64EncodedString() as Any } ?? NSNull()]
            try await api.mutate("save_avatar", payload: payload)
            try await refresh()
            feedback = image == nil ? "Foto eliminada." : "Foto guardada."
        }
    }

    private func changeRelationship(_ action: String, id: String) {
        perform {
            try await api.mutate(action, payload: ["id": id])
            try await refresh()
            if action == "request" { feedback = "Solicitud enviada." }
        }
    }

    private func inviteToRoom(_ friendID: String) {
        guard let name = overview?.me?.name else { return }
        perform {
            let room = try await WeBossMedia.request("room", ["name": name])
            guard let code = room["roomCode"] as? String, !code.isEmpty,
                  let server = room["serverUrl"] as? String, !server.isEmpty else {
                throw WeBossFriendUIError(code: "room_unavailable")
            }
            try await api.mutate("invite_room", payload: ["id": friendID, "roomCode": code, "serverUrl": server])
            feedback = "Invitación enviada."
        }
    }

    private func refresh() async throws {
        guard account != nil else { return }
        let newAccess = try await api.action("access_status", as: WeBossFriendsAPI.Access.self)
        access = newAccess.state
        api.setPresence(account: nil, share: false)
        guard access == "admitted" else {
            overview = nil
            lookup = nil
            playlistSettings = nil
            return
        }
        let newOverview = try await api.action("overview", as: WeBossFriendsAPI.Overview.self)
        if displayName.isEmpty || displayName == overview?.me?.name {
            displayName = newOverview.me?.name ?? ""
        }
        overview = newOverview
        if let me = newOverview.me {
            api.setPresence(account: account, share: me.liveTrackVisible == true)
        }
        if newOverview.me != nil {
            try await loadPlaylistSettings()
        }
    }

    private func loadPlaylistSettings() async throws {
        playlistSettings = try await api.action("playlists_settings", as: PlaylistSettings.self)
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        feedback = nil
        errorMessage = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await operation()
            } catch {
                show(error)
            }
        }
    }

    private func show(_ error: Error) {
        guard !(error is CancellationError) else { return }
        if account != nil, let failure = error as? WeBossFriendsAPI.Failure,
           failure.reason == "login_required" || [400, 401, 403].contains(failure.status),
           (try? api.restore()) == nil {
            clearSession()
            errorMessage = "Tu sesión ha caducado. Vuelve a iniciar sesión."
            return
        }
        errorMessage = (error as? WeBossFriendUIError)?.errorDescription
            ?? (error as? LocalizedError)?.errorDescription
            ?? "No se pudo completar la operación. Inténtalo de nuevo."
    }

    private func clearSession() {
        account = nil
        access = nil
        overview = nil
        lookup = nil
        playlistSettings = nil
        displayName = ""
        friendID = ""
        accessCode = ""
    }

    private func copy(_ value: String, message: String) {
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        feedback = message
    }

    private func accessDescription(_ value: String) -> String {
        switch value {
        case "pending": return "Tu solicitud está pendiente."
        case "approved": return "Introduce tu código para activar Amigos."
        case "expired": return "Tu código anterior ha caducado."
        case "rejected": return "Tu solicitud de acceso fue rechazada."
        default: return "Solicita acceso o introduce el código que te han dado."
        }
    }

    private static func digits(_ text: String, max: Int) -> String {
        String(text.filter { "0123456789".contains($0) }.prefix(max))
    }

    private struct AccessRedemption: Decodable {
        let error: String?
    }

    private struct PlaylistSettings: Decodable {
        let visible: Bool
        let published: [PublishedPlaylist]
    }

    private struct PublishedPlaylist: Decodable, Identifiable {
        let sourceId: String
        let name: String
        var id: String { sourceId }
    }

    fileprivate enum Detail: Identifiable {
        case playlists(WeBossFriendsAPI.Profile)
        case wrapped(WeBossFriendsAPI.Profile)
        case wrappedPreview
        case localPlaylists

        var id: String {
            switch self {
            case .playlists(let friend): return "playlists:\(friend.id)"
            case .wrapped(let friend): return "wrapped:\(friend.id)"
            case .wrappedPreview: return "wrappedPreview"
            case .localPlaylists: return "localPlaylists"
            }
        }
    }
}

private struct WeBossFriendUIError: LocalizedError {
    let code: String

    var errorDescription: String? {
        switch code {
        case "invalid_code", "code_invalid": return "El código no es válido."
        case "code_expired", "expired_code": return "El código ha caducado."
        case "invalid_avatar": return "No se pudo preparar esa foto."
        case "unavailable": return "El contenido ya no está disponible."
        case "room_unavailable": return "No se pudo abrir una sala para enviar la invitación."
        case "wrapped_empty": return "Aún no hay suficientes escuchas para preparar tu Wrapped."
        default: return "No se pudo completar la operación. Comprueba el código o vuelve a intentarlo."
        }
    }
}

@MainActor
private struct WeBossFriendAvatar: View {
    let profile: WeBossFriendsAPI.Profile
    let api: WeBossFriendsAPI
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(profile.name.prefix(1).uppercased())
                    .font(.headline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.purple.opacity(0.25))
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: profile.avatarRevision) {
            image = nil
            guard let revision = profile.avatarRevision else { return }
            let base64 = try? await api.action(
                "avatar", payload: ["id": profile.id, "revision": revision], as: String?.self
            )
            guard !Task.isCancelled, let base64, let data = Data(base64Encoded: base64) else { return }
            image = UIImage(data: data)
        }
    }
}

@MainActor
private struct WeBossFriendPhotoPicker: UIViewControllerRepresentable {
    let completion: @MainActor (Result<Data?, Error>) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(completion: completion)
    }

    @MainActor
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: @MainActor (Result<Data?, Error>) -> Void

        init(completion: @escaping @MainActor (Result<Data?, Error>) -> Void) {
            self.completion = completion
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else {
                completion(.success(nil))
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        self.completion(.failure(error))
                    } else if let image = object as? UIImage, let data = self.avatarJPEG(image) {
                        self.completion(.success(data))
                    } else {
                        self.completion(.failure(WeBossFriendUIError(code: "invalid_avatar")))
                    }
                }
            }
        }

        private func avatarJPEG(_ image: UIImage) -> Data? {
            let side = min(image.size.width, image.size.height)
            guard side > 0 else { return nil }
            let scale = 144 / side
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 144, height: 144), format: format)
            let cropped = renderer.image { _ in
                image.draw(in: CGRect(
                    x: (144 - size.width) / 2, y: (144 - size.height) / 2,
                    width: size.width, height: size.height
                ))
            }
            let qualities: [CGFloat] = [0.86, 0.72, 0.58]
            return qualities.lazy
                .compactMap { cropped.jpegData(compressionQuality: $0) }
                .first { $0.count <= 24_576 }
        }
    }
}

@MainActor
private struct WeBossFriendDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let detail: WeBossFriendsView.Detail
    let api: WeBossFriendsAPI
    let onPublished: (String) -> Void
    @State private var playlists: [PlaylistSummary]?
    @State private var localPlaylists: [LocalPlaylist]?
    @State private var wrapped: WeBossFriendsAPI.Wrapped?
    @State private var errorMessage: String?
    @State private var loading = true
    @State private var wrappedSummary: [String: Any]?
    @State private var publishing = false
    @State private var pendingPublication: Publication?

    private var confirmingPublication: Binding<Bool> {
        Binding(
            get: { pendingPublication != nil },
            set: { if !$0 { pendingPublication = nil } }
        )
    }

    var body: some View {
        NavigationView {
            List {
                if loading {
                    ProgressView()
                } else if let wrapped {
                    Section("Wrapped \(String(wrapped.year))") {
                        Text("\(wrapped.minutes.formatted()) minutos escuchados")
                    }
                    Section("Artistas más escuchados") {
                        ForEach(wrapped.artists.indices, id: \.self) { Text(wrapped.artists[$0]) }
                    }
                    Section("Canciones más escuchadas") {
                        ForEach(wrapped.tracks.indices, id: \.self) { Text(wrapped.tracks[$0]) }
                    }
                    if case .wrappedPreview = detail {
                        Section {
                            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                            Text("Compartirás los minutos escuchados y tus artistas y canciones principales con tus amigos.")
                                .foregroundStyle(.secondary)
                            Button("Compartir Wrapped") { pendingPublication = .wrapped }
                                .disabled(publishing)
                            if publishing { ProgressView() }
                        }
                    }
                } else if let localPlaylists {
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                    if localPlaylists.isEmpty {
                        Text("No hay listas locales para compartir.").foregroundStyle(.secondary)
                    }
                    ForEach(localPlaylists) { playlist in
                        Button(playlist.name) { selectPlaylist(playlist) }
                            .disabled(publishing)
                    }
                    if publishing { ProgressView() }
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                } else if let playlists {
                    if playlists.isEmpty {
                        Text("No hay listas visibles.").foregroundStyle(.secondary)
                    }
                    ForEach(playlists) { item in
                        if case .playlists(let friend) = detail {
                            NavigationLink {
                                WeBossFriendPlaylistView(friendID: friend.id, summary: item, api: api)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name)
                                    Text("\(item.songCount) canciones")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .confirmationDialog(
            "¿Compartir con tus amigos?",
            isPresented: confirmingPublication,
            titleVisibility: .visible,
            presenting: pendingPublication
        ) { publication in
            Button("Compartir") { publish(publication) }
        } message: { publication in
            switch publication {
            case .wrapped:
                Text("Se compartirá tu Wrapped de este año.")
            case .playlist(let playlist):
                Text("\(playlist.name) · \(playlist.tracks.count) canciones")
            }
        }
        .task {
            defer { loading = false }
            do {
                switch detail {
                case .playlists(let friend):
                    playlists = try await api.action("friend_playlists", payload: ["friendId": friend.id],
                                                     as: [PlaylistSummary].self)
                case .wrapped(let friend):
                    wrapped = try await api.action("wrapped", payload: ["id": friend.id],
                                                   as: WeBossFriendsAPI.Wrapped?.self)
                    if wrapped == nil { throw WeBossFriendUIError(code: "unavailable") }
                case .wrappedPreview:
                    try await prepareWrapped()
                case .localPlaylists:
                    let response = try await WeBossMedia.request("lists", [:])
                    let data = try JSONSerialization.data(withJSONObject: response)
                    localPlaylists = try JSONDecoder().decode(LocalPlaylists.self, from: data).lists
                }
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? "No se pudo cargar el contenido."
            }
        }
    }

    private func prepareWrapped() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let year = calendar.component(.year, from: Date())
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else {
            throw WeBossFriendUIError(code: "wrapped_empty")
        }
        let summary = try await WeBossMedia.request("wrapped", [
            "start": String(Int64(start.timeIntervalSince1970 * 1_000)),
            "year": String(year)
        ])
        let data = try JSONSerialization.data(withJSONObject: summary)
        wrapped = try JSONDecoder().decode(WeBossFriendsAPI.Wrapped.self, from: data)
        wrappedSummary = summary
    }

    private func selectPlaylist(_ playlist: LocalPlaylist) {
        guard !publishing else { return }
        publishing = true
        errorMessage = nil
        Task { @MainActor in
            defer { publishing = false }
            do {
                let response = try await WeBossMedia.request("list", ["id": playlist.id])
                let data = try JSONSerialization.data(withJSONObject: response)
                let prepared = try JSONDecoder().decode(PreparedPlaylist.self, from: data)
                guard !prepared.tracks.isEmpty else {
                    errorMessage = "La lista está vacía."
                    return
                }
                pendingPublication = .playlist(prepared)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "No se pudo preparar la lista."
            }
        }
    }

    private func publish(_ publication: Publication) {
        guard !publishing else { return }
        publishing = true
        errorMessage = nil
        Task { @MainActor in
            defer { publishing = false }
            do {
                switch publication {
                case .wrapped:
                    guard let wrappedSummary else { return }
                    try await api.mutate("publish_wrapped", payload: ["summary": wrappedSummary])
                    onPublished("Wrapped compartido con tus amigos.")
                case .playlist(let playlist):
                    try await api.mutate("playlist_publish", payload: [
                        "sourceId": playlist.sourceId,
                        "name": playlist.name,
                        "tracks": playlist.tracks.map { ["id": $0.id, "title": $0.title, "artist": $0.artist] }
                    ])
                    onPublished("Lista publicada. Puedes ajustar su visibilidad en Privacidad.")
                }
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "No se pudo compartir."
            }
        }
    }

    private var title: String {
        switch detail {
        case .playlists(let friend): return "Listas de \(friend.name)"
        case .wrapped(let friend): return "Wrapped de \(friend.name)"
        case .wrappedPreview: return "Tu Wrapped"
        case .localPlaylists: return "Compartir una lista"
        }
    }

    private enum Publication {
        case wrapped
        case playlist(PreparedPlaylist)
    }

    private struct LocalPlaylists: Decodable {
        let lists: [LocalPlaylist]
    }

    private struct LocalPlaylist: Decodable, Identifiable {
        let id: String
        let name: String
    }

    private struct PreparedPlaylist: Decodable {
        let sourceId: String
        let name: String
        let tracks: [WeBossFriendPlaylistTrack]
    }

    fileprivate struct PlaylistSummary: Decodable, Identifiable {
        let id: String
        let name: String
        let songCount: Int
    }
}

@MainActor
private struct WeBossFriendPlaylistView: View {
    let friendID: String
    let summary: WeBossFriendDetailView.PlaylistSummary
    let api: WeBossFriendsAPI
    @State private var playlist: Playlist?
    @State private var errorMessage: String?
    @State private var working = false
    @State private var playbackFeedback: String?

    var body: some View {
        List {
            if let playbackFeedback {
                Text(playbackFeedback).foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            if let playlist {
                ForEach(playlist.tracks.indices, id: \.self) { index in
                    let track = playlist.tracks[index]
                    Button {
                        play(track)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title).foregroundStyle(.primary)
                                if !track.artist.isEmpty {
                                    Text(track.artist)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "play.circle")
                        }
                    }
                    .accessibilityLabel("Reproducir \(track.title)")
                    .disabled(working)
                }
            } else if errorMessage == nil {
                ProgressView()
            }
        }
        .navigationTitle(summary.name)
        .toolbar {
            if let playlist, !playlist.tracks.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Copiar lista") { copyPlaylist() }
                        .disabled(working)
                }
            }
        }
        .task {
            do {
                _ = try await reload()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "No se pudo cargar la lista."
            }
        }
    }

    private func reload() async throws -> Playlist {
        let current = try await api.action(
            "friend_playlist", payload: ["friendId": friendID, "id": summary.id], as: Playlist?.self
        )
        playlist = current
        guard let current else { throw WeBossFriendUIError(code: "unavailable") }
        return current
    }

    private func play(_ track: WeBossFriendPlaylistTrack) {
        run {
            let current = try await reload()
            guard current.tracks.contains(where: { $0.id == track.id }),
                  track.id.utf8.count == 11,
                  track.id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else {
                throw WeBossFriendUIError(code: "unavailable")
            }
            _ = try await WeBossMedia.request("play", ["id": track.id])
            playbackFeedback = "Enviada al reproductor: \(track.title)"
        }
    }

    private func copyPlaylist() {
        run {
            let current = try await reload()
            guard !current.tracks.isEmpty else { throw WeBossFriendUIError(code: "unavailable") }
            let tracks = try JSONEncoder().encode(current.tracks)
            _ = try await WeBossMedia.request("copy", [
                "name": current.name,
                "tracks": String(decoding: tracks, as: UTF8.self)
            ])
            playbackFeedback = "Lista copiada en tu biblioteca."
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        errorMessage = nil
        playbackFeedback = nil
        Task { @MainActor in
            defer { working = false }
            do {
                try await operation()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "No se pudo completar la operación."
            }
        }
    }

    private struct Playlist: Decodable {
        let name: String
        let tracks: [WeBossFriendPlaylistTrack]
    }
}

private struct WeBossFriendPlaylistTrack: Codable {
    let id: String
    let title: String
    let artist: String
}
