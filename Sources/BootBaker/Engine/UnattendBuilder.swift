import Foundation

/// Optional tweaks for Windows Setup, written to the USB as autounattend.xml.
struct SetupTweaks: Equatable, Codable {
    /// Skip the TPM 2.0, Secure Boot, RAM, CPU and storage checks (Windows 11).
    var bypassHardwareChecks = false
    /// Allow setting up without a Microsoft account / network.
    var allowOfflineAccount = false
    /// If non-empty, create this local administrator account (no password; set one after first sign-in).
    var localAccountName = ""
    /// Answer the privacy/telemetry questions with the most private choice and skip the EULA page.
    var skipPrivacyQuestions = false
    /// Stop Windows from turning on BitLocker device encryption automatically.
    var disableDeviceEncryption = false
    /// Use this Mac's region and keyboard (e.g. "fr-FR").
    var regionFromMac = false

    var isEmpty: Bool {
        !bypassHardwareChecks && !allowOfflineAccount && trimmedAccount.isEmpty
            && !skipPrivacyQuestions && !disableDeviceEncryption && !regionFromMac
    }

    var trimmedAccount: String { localAccountName.trimmingCharacters(in: .whitespaces) }

    /// Windows user names cannot contain these characters and cannot exceed 20 characters.
    static func validateAccountName(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return nil }
        if n.count > 20 { return "Use at most 20 characters." }
        let forbidden = CharacterSet(charactersIn: "\"/\\[]:;|=,+*?<>@")
        if n.unicodeScalars.contains(where: forbidden.contains) { return "Remove characters like / \\ [ ] : ; | = , + * ? < > @ \"" }
        if ["administrator", "guest", "defaultaccount", "system"].contains(n.lowercased()) { return "That name is reserved by Windows." }
        return nil
    }
}

enum UnattendBuilder {
    static let architectures = ["amd64", "arm64"]

    static func xml(_ t: SetupTweaks, locale: Locale = .current) -> String {
        var passes: [String] = []

        // windowsPE: LabConfig keys make Setup skip the Windows 11 hardware checks.
        var pe: [String] = []
        if t.bypassHardwareChecks {
            let keys = ["BypassTPMCheck", "BypassSecureBootCheck", "BypassRAMCheck", "BypassCPUCheck", "BypassStorageCheck"]
            pe = keys.map { "reg add HKLM\\SYSTEM\\Setup\\LabConfig /v \($0) /t REG_DWORD /d 1 /f" }
        }
        var peComponents: [String] = []
        for arch in architectures {
            var body = ""
            if t.regionFromMac, let tag = languageTag(locale) {
                peComponents.append(component("Microsoft-Windows-International-Core-WinPE", arch: arch, body: """
                    <InputLocale>\(tag)</InputLocale>
                    <UserLocale>\(tag)</UserLocale>
                """))
            }
            if !pe.isEmpty {
                body = runSynchronous(pe, element: "RunSynchronous", command: "RunSynchronousCommand")
                peComponents.append(component("Microsoft-Windows-Setup", arch: arch, body: body))
            }
        }
        if !peComponents.isEmpty { passes.append(pass("windowsPE", peComponents)) }

        // specialize: registry tweaks applied to the installed system.
        var spec: [String] = []
        if t.allowOfflineAccount {
            spec.append("reg add HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\OOBE /v BypassNRO /t REG_DWORD /d 1 /f")
        }
        if t.disableDeviceEncryption {
            spec.append("reg add HKLM\\SYSTEM\\CurrentControlSet\\Control\\BitLocker /v PreventDeviceEncryption /t REG_DWORD /d 1 /f")
        }
        if !spec.isEmpty {
            passes.append(pass("specialize", architectures.map {
                component("Microsoft-Windows-Deployment", arch: $0,
                          body: runSynchronous(spec, element: "RunSynchronous", command: "RunSynchronousCommand"))
            }))
        }

        // oobeSystem: first-boot questions and the local account.
        var oobeComponents: [String] = []
        for arch in architectures {
            if t.regionFromMac, let tag = languageTag(locale) {
                oobeComponents.append(component("Microsoft-Windows-International-Core", arch: arch, body: """
                    <InputLocale>\(tag)</InputLocale>
                    <UserLocale>\(tag)</UserLocale>
                """))
            }
            var shell: [String] = []
            var oobe: [String] = []
            if t.skipPrivacyQuestions {
                oobe.append("<HideEULAPage>true</HideEULAPage>")
                oobe.append("<ProtectYourPC>3</ProtectYourPC>")
            }
            let account = t.trimmedAccount
            if !account.isEmpty {
                oobe.append("<HideOnlineAccountScreens>true</HideOnlineAccountScreens>")
                let name = escape(account)
                shell.append("""
                    <UserAccounts>
                      <LocalAccounts>
                        <LocalAccount wcm:action="add">
                          <Name>\(name)</Name>
                          <DisplayName>\(name)</DisplayName>
                          <Group>Administrators</Group>
                          <Password><Value></Value><PlainText>true</PlainText></Password>
                        </LocalAccount>
                      </LocalAccounts>
                    </UserAccounts>
                """)
            }
            if !oobe.isEmpty {
                shell.insert("<OOBE>\n" + oobe.map { "  " + $0 }.joined(separator: "\n") + "\n</OOBE>", at: 0)
            }
            if !shell.isEmpty {
                oobeComponents.append(component("Microsoft-Windows-Shell-Setup", arch: arch, body: shell.joined(separator: "\n")))
            }
        }
        if !oobeComponents.isEmpty { passes.append(pass("oobeSystem", oobeComponents)) }

        return """
        <?xml version="1.0" encoding="utf-8"?>
        <!-- Generated by BootBaker -->
        <unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
        \(passes.joined(separator: "\n"))
        </unattend>

        """
    }

    /// "en_US" -> "en-US"
    static func languageTag(_ locale: Locale) -> String? {
        guard let lang = locale.language.languageCode?.identifier else { return nil }
        if let region = locale.region?.identifier { return "\(lang)-\(region)" }
        return lang
    }

    private static func pass(_ name: String, _ components: [String]) -> String {
        "  <settings pass=\"\(name)\">\n" + components.joined(separator: "\n") + "\n  </settings>"
    }

    private static func component(_ name: String, arch: String, body: String) -> String {
        let indented = body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "      " + $0.trimmingCharacters(in: .init(charactersIn: " ")).replacingOccurrences(of: "\t", with: "") }
            .joined(separator: "\n")
        return """
            <component name="\(name)" processorArchitecture="\(arch)" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
        \(indented)
            </component>
        """
    }

    private static func runSynchronous(_ commands: [String], element: String, command: String) -> String {
        var s = "<\(element)>\n"
        for (i, c) in commands.enumerated() {
            s += "  <\(command) wcm:action=\"add\"><Order>\(i + 1)</Order><Path>\(escape(c))</Path></\(command)>\n"
        }
        return s + "</\(element)>"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
