// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// Liquid Glass is iOS 26 and later. On iOS 15 these give the same placements
/// a material background so the buttons, notices and overlays stay legible.
extension View {
    @ViewBuilder
    func umlGlassInteractiveCircle() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(.regularMaterial, in: Circle())
        }
    }

    @ViewBuilder
    func umlGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }

    @ViewBuilder
    func umlGlassRectangle(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder
    func umlGlassEffectID<ID: Hashable>(_ identifier: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            glassEffectID(identifier, in: namespace)
        } else {
            self
        }
    }
}
