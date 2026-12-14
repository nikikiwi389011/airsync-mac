//
//  PhonePhotosSettingsView.swift
//  airsync-mac
//

import SwiftUI

struct PhonePhotosSettingsView: View {
    @ObservedObject private var photos = PhonePhotos.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toggle("phonePhotos.showNew", icon: "camera", isOn: $photos.showsNew)
            caption(L("phonePhotos.showNew.text"))
            toggle("phonePhotos.link", icon: "photo.stack", isOn: $photos.linksToPhotos)
            caption(L("phonePhotos.link.text"))
            if let status {
                HStack {
                    caption(status)
                    if photos.state != .linking {
                        Button(L(photos.state == .albumGone ? "phonePhotos.link.restore" : "phonePhotos.link.now")) { photos.openAndLink() }
                    }
                }
            }
        }
    }

    private func toggle(_ key: String, icon: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Label(L(key), systemImage: icon)
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String? {
        switch photos.state {
        case .off: nil
        case .waitingForPhotos: L("phonePhotos.state.photos")
        case .waitingForPhone: L("phonePhotos.state.phone")
        case .linking: L("phonePhotos.state.linking")
        case .albumGone: L("phonePhotos.state.albumGone")
        case .done(let count): String(format: L("phonePhotos.state.done"), count)
        case .failed(let problem): problem
        }
    }
}
