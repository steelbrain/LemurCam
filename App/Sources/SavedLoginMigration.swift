import Foundation

/// Keeps logins out of the saved cameras: they belong in the Keychain.
internal enum SavedLoginMigration {
    /// Older versions could leave credentials inside saved URLs (an RTSP URL with an
    /// empty user name or with a `/`, `?`, `#` or `@` in its userinfo, an ONVIF camera's
    /// host typed as `user:password@host`, or an ONVIF stream URI reported by the
    /// camera). Moves them out once on load: the ones of an RTSP URL or a host go to the
    /// Keychain unless it already holds some for the source. If
    /// the Keychain can't be used, the URL is left as it is rather than losing the only
    /// copy of the credentials. So is an ambiguous URL (see
    /// `SourceCredentials.hasAmbiguousUserInfo`) whose source already has saved
    /// credentials: what it holds before its last `@` is only a reading, and may be
    /// part of the address rather than a login to drop. An ambiguous RTSP URL that
    /// `URLComponents` still reads as an address is never rewritten either: a login in
    /// the path (`rtsp://frontdoor.local:554/user=admin&password=p@ss`) would be split at
    /// the `@` in its password and the address lost. IPCamKit refuses such a URL with a
    /// message saying how to write the `@`, and the edit form asks for the same fix. An
    /// ONVIF stream URI goes by the rule it is saved and connected to by
    /// (`SourceCredentials.strippingUserInfo(fromReportedURI:onvifHost:)`), which splits
    /// it only where its last `@` ends a login, drops the login it takes out, and
    /// writes `%40` for an `@` that IPCamKit would refuse after the camera's host or
    /// an IP address.
    static func movingLogins(of saved: [CameraSource], to keychain: any CredentialStore) -> [CameraSource] {
        var sources = saved
        var migrated = 0
        for index in sources.indices {
            let source = sources[index]
            if hasAmbiguousURLReadableAsAnAddress(source.sourceType) {
                Log.app.error("Left the saved URL of '\(source.name)' as it is: it can't be read reliably")
                continue
            }
            let (cleanType, urlCredentials) = sanitizing(source.sourceType)
            guard cleanType != source.sourceType else { continue }
            if let urlCredentials {
                do {
                    if try keychain.retrieve(for: source.id) == nil {
                        try keychain.save(credentials: urlCredentials, for: source.id)
                    } else if case .rtsp(let info) = source.sourceType,
                              SourceCredentials.hasAmbiguousUserInfo(info.url) {
                        Log.app.error("Left the saved URL of '\(source.name)' as it is: it can't be read reliably")
                        continue
                    }
                } catch {
                    Log.app.error("Left credentials in the saved URL of '\(source.name)': Keychain unavailable")
                    continue
                }
            }
            sources[index].sourceType = cleanType
            migrated += 1
        }
        if migrated > 0 {
            Log.app.info("Rewrote \(migrated) saved camera URL(s) to take out credentials or let IPCamKit read them")
        }
        return sources
    }

    /// Strip credentials embedded in source URLs so they are never written to the
    /// persisted source JSON. Enforced here, at the persistence boundary, so every
    /// caller (add, edit, load, future) is covered. Credentials from an `.rtsp` URL, or
    /// from the host of an `.onvif` camera, are returned to be routed to the Keychain. An
    /// `.onvif` stream URI comes from the
    /// camera, and some cameras put their RTSP login in it; that userinfo is dropped,
    /// since the URI is re-fetched from the camera on every connect and the stored
    /// copy is only a fallback. It is split at its last `@` only when that `@` ends a
    /// login (`SourceCredentials.strippingUserInfo(fromReportedURI:onvifHost:)`), so a
    /// login in its query (`?password=Adm1n@2024`) doesn't cost the address.
    static func sanitizing(_ sourceType: SourceType) -> (SourceType, SourceCredentials?) {
        switch sourceType {
        case .rtsp(let info):
            let (cleanedURL, credentials) = SourceCredentials.extractingFromRTSPURL(info.url)
            return (.rtsp(RTSPSourceInfo(url: cleanedURL)), credentials)
        case .onvif(var info):
            let credentials = takeLogin(outOfHostOf: &info)
            let host = info.host
            info.streamURI = info.streamURI.flatMap { uri in
                SourceCredentials.strippingUserInfo(fromReportedURI: uri, onvifHost: host)
            }
            return (.onvif(info), credentials)
        }
    }

    /// Whether the saved RTSP URL has ambiguous userinfo (see
    /// `SourceCredentials.hasAmbiguousUserInfo`) yet parses as an address, so the part
    /// before its last `@` may well be address rather than login. Not an ONVIF stream
    /// URI: v1.5 saved those as reported, so this kept the login in
    /// `rtsp://admin:1234/5@192.168.1.5/s` and `rtsp://admin:pw@192.168.1.5/s?a=b@c`.
    private static func hasAmbiguousURLReadableAsAnAddress(_ sourceType: SourceType) -> Bool {
        guard case .rtsp(let info) = sourceType, SourceCredentials.hasAmbiguousUserInfo(info.url) else { return false }
        return URLComponents(cameraURL: info.url) != nil
    }

    /// The login typed before the address in an ONVIF camera's Host field, which up to
    /// v1.5 took one (`admin:secret@192.168.1.64`), saved it and showed it in the camera
    /// list. The form now refuses it (`ONVIFHostInput`).
    private static func takeLogin(outOfHostOf info: inout ONVIFSourceInfo) -> SourceCredentials? {
        guard info.host.contains("@") else { return nil }
        let scheme = "rtsp://"
        let (url, credentials) = SourceCredentials.extractingFromRTSPURL(scheme + info.host)
        let host = String(url.dropFirst(scheme.count))
        guard !host.isEmpty, !host.contains("@") else { return nil }
        info.host = host
        return credentials
    }
}
