import SwiftUI

/// Credits for the open-source libraries in the app. The LGPL asks that people can read the
/// licence and rebuild the app with their own copy of the library, so this also says where
/// the full source is.
struct LicensesView: View {
    private struct Component: Identifiable {
        let name: String
        let license: String
        var id: String { name }
    }

    private static let components = [
        Component(name: "MPVKit", license: "LGPL 3.0"),
        Component(name: "mpv (libmpv)", license: "LGPL 2.1 or later"),
        Component(name: "FFmpeg", license: "LGPL"),
        Component(name: "libplacebo, libbluray, GnuTLS, FriBidi", license: "LGPL 2.1 or later"),
        Component(name: "GMP, Nettle", license: "LGPL 3.0 or later"),
        Component(name: "MoltenVK, Shaderc, OpenSSL", license: "Apache 2.0"),
        Component(name: "HarfBuzz, Little CMS, libdovi", license: "MIT"),
        Component(name: "libass", license: "ISC"),
        Component(name: "FreeType", license: "FreeType License"),
        Component(name: "dav1d, uavs3d", license: "BSD"),
        Component(name: "libunibreak", license: "zlib"),
        Component(name: "uchardet", license: "MPL 1.1"),
    ]

    private static let texts = [
        ("GNU LGPL 2.1", "LGPL-2.1"), ("GNU LGPL 3.0", "LGPL-3.0"),
        ("GNU GPL 3.0 (referred to by LGPL 3.0)", "GPL-3.0"), ("Apache License 2.0", "Apache-2.0"),
    ]

    var body: some View {
        List {
            Section {
                Text("This app is open source. The complete source, with the project that builds it, is at github.com/steingmo/xstream-player. The video libraries are at github.com/mpvkit/MPVKit. You may change those libraries and rebuild the app with them.")
                    .font(.callout)
                    .focusable()
            }
            Section("Libraries") {
                ForEach(Self.components) { component in
                    LabeledContent(component.name, value: component.license).focusable()
                }
            }
            Section("License Texts") {
                ForEach(Self.texts, id: \.1) { title, file in
                    NavigationLink(title) { LicenseText(title: title, file: file) }
                }
            }
        }
        .navigationTitle("Open-Source Licenses")
    }
}

private struct LicenseText: View {
    let title: String
    let file: String

    /// The remote scrolls by moving focus, so the text is split into focusable paragraphs.
    private var paragraphs: [String] {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n\n")
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        List(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
            Text(paragraph).font(.caption).focusable()
        }
        .navigationTitle(title)
    }
}
