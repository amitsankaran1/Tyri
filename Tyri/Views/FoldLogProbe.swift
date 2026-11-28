//
//  FoldLogProbe.swift
//  Tyri
//
//  TSK-173 Duo fold log experiment. An invisible view behind the app root that
//  reports hinge state (UIHingeInteraction, iOS 27.1+) and its window scene's
//  screen to FoldLogStore. Never reads UIScreen.main. No layout or input effect.
//  Temporary: remove with the experiment (docs/specs/2026-11-28-duo-fold-log.md).
//

import SwiftUI
import UIKit

struct FoldLogProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView { ProbeView() }
    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            backgroundColor = .clear
            if #available(iOS 27.1, *) {
                addInteraction(UIHingeInteraction { _, update in
                    Self.report(update.hinge)
                })
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportScreen()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Folding resizes and moves the existing scene, which lays this view out again.
            reportScreen()
        }

        private func reportScreen() {
            let info = window?.windowScene.map { scene -> FoldScreenInfo in
                let screen = scene.screen
                return FoldScreenInfo(
                    width: screen.bounds.width, height: screen.bounds.height, scale: screen.scale,
                    nativeWidth: screen.nativeBounds.width, nativeHeight: screen.nativeBounds.height
                )
            }
            FoldLogStore.shared.screenChanged(info)
        }

        @available(iOS 27.1, *)
        private static func report(_ hinge: UIHinge?) {
            guard let hinge else {
                FoldLogStore.shared.hingeChanged(status: .unavailable, angleDegrees: nil)
                return
            }
            let status: FoldHingeStatus
            switch hinge.status {
            case .closed: status = .closed
            case .partiallyOpen: status = .partiallyOpen
            case .fullyOpen: status = .fullyOpen
            default: status = .unknown
            }
            FoldLogStore.shared.hingeChanged(status: status, angleDegrees: Double(hinge.angle) * 180 / .pi)
        }
    }
}
