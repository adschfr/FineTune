//
//  FluidMenuBarExtraWindow.swift
//  FluidMenuBarExtra
//
//  Created by Lukas Romsicki on 2022-12-16.
//  Copyright © 2022 Lukas Romsicki.
//

import AppKit
import SwiftUI

/// A custom window configured to behave as closely to an `NSMenu` as possible.
///
/// `FluidMenuBarExtraWindow` listens for changes to the size of its content and
/// automatically adjusts its frame to match.
final class FluidMenuBarExtraWindow<Content: View>: NSPanel {
    private let content: () -> Content
    weak var statusItem: FluidMenuBarExtraStatusItem? = nil

    /// Glass on macOS 26 and later, the popover material before.
    private lazy var backgroundView: NSView = {
        if #available(macOS 26.0, *), PanelAppearance.usesGlass {
            let view = NSGlassEffectView()
            view.style = .regular
            view.cornerRadius = PanelAppearance.glassCornerRadius
            view.translatesAutoresizingMaskIntoConstraints = true
            return view
        }
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = .popover
        view.translatesAutoresizingMaskIntoConstraints = true
        return view
    }()

    private var rootView: some View {
        content()
            .modifier(RootViewModifier(windowTitle: title))
            .onSizeUpdate { [weak self] size in
                self?.contentSizeDidUpdate(to: size)
            }
    }

    private lazy var hostingView: NSHostingView<AnyView> = {
        let view = NSHostingView(rootView: AnyView(rootView))
        // Disable NSHostingView's default automatic sizing behavior.
        view.sizingOptions = []
        view.isVerticalContentSizeConstraintActive = false
        view.isHorizontalContentSizeConstraintActive = false
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    init(title: String,
         animation: NSWindow.AnimationBehavior = .none,
         content: @escaping () -> Content) {
        self.content = content

        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.title = title

        isMovable = false
        isMovableByWindowBackground = false
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        if PanelAppearance.isGlass {
            // The glass is the only background; a window colour behind it would show through.
            backgroundColor = .clear
        }
        titleVisibility = .hidden
        titlebarAppearsTransparent = true

        animationBehavior = animation
        collectionBehavior = [.stationary, .moveToActiveSpace, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        contentView = backgroundView
        backgroundView.addSubview(hostingView)
        setContentSize(hostingView.intrinsicContentSize)

        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: backgroundView.topAnchor),
            hostingView.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            hostingView.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor)
        ])
    }

    /// The latest content size waiting to be applied. Several updates in one turn of the
    /// run loop resize the window once, to the last of them.
    private var pendingContentSize: CGSize?

    private func contentSizeDidUpdate(to size: CGSize) {
        guard PanelPlacement.isUsableContentSize(size), frame.size != size else {
            return
        }

        let isFirstInThisTurn = pendingContentSize == nil
        pendingContentSize = size
        guard isFirstInThisTurn else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, let size = self.pendingContentSize else { return }
            self.pendingContentSize = nil
            self.statusItem?.setWindowFrame(size: size, animate: true)
        }
    }
}
