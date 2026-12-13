//
//  MirrorDropInView.swift
//  airsync-mac
//

import SwiftUI

/// Over the mirror, while files from this Mac are dropped into it.
struct MirrorDropInView: View {
    @ObservedObject private var dropIn = MirrorDropIn.shared

    var body: some View {
        VStack {
            Spacer()
            if let status = dropIn.status {
                content(status)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.8), in: .rect(cornerRadius: 18))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropIn.status == nil)
    }

    @ViewBuilder
    private func content(_ status: MirrorDropIn.Status) -> some View {
        switch status {
        case .saveOnly:
            Label(L("mirrorDrop.saveOnly"), systemImage: "arrow.down.circle")
        case .sending(let count, let progress):
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(count == 1 ? L("mirrorDrop.sending") : String(format: L("mirrorDrop.sending.many"), count))
                    ProgressView(value: progress).progressViewStyle(.linear).tint(.white)
                }
                .frame(maxWidth: 180)
                Button { dropIn.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("mirrorDrop.cancel"))
            }
        case .saved(let count):
            Label(count == 1 ? L("mirrorDrop.saved") : String(format: L("mirrorDrop.saved.many"), count), systemImage: "checkmark.circle.fill")
        case .failed:
            Label(L("mirrorDrop.failed"), systemImage: "exclamationmark.circle.fill")
        }
    }
}
