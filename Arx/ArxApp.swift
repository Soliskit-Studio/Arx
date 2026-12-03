//
//  ArxApp.swift
//  Arx
//
//  Created by David Solis on 11/14/26.
//

import SwiftUI

private let mainWindowMinWidth: CGFloat = 680
private let mainWindowMinHeight: CGFloat = 420

@main
internal struct ArxApp: App {
  @State private var model: BridgeViewModel?

  internal var body: some Scene {
    Window("Arx", id: "main") {
      if let model {
        #if os(macOS)
          ContentView(model: model)
            .frame(minWidth: mainWindowMinWidth, minHeight: mainWindowMinHeight)
        #else
          ContentView(model: model)
        #endif
      }
    }
    #if os(macOS)
      .windowResizability(.contentMinSize)
    #endif
  }

  internal init() {
    // The embedded helper and its fixture probe run before any UI exists.
    if ProcessInfo.processInfo.arguments.contains("--sections-local-worker") {
      exit(ARXSectionWorker.run())
    }
    if ProcessInfo.processInfo.arguments.contains("--sections-local-helper-fixtures") {
      exit(SectionsHelperFixtureProbe.run())
    }
    _model = State(initialValue: BridgeViewModel())
  }
}
