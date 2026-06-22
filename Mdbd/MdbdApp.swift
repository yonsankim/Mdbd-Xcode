//
//  MdbdApp.swift
//  Mdbd
//
//  Created by Yonsan Kim  on 2026/06/19.
//

import SwiftUI

@main
struct MdbdApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 640, minHeight: 480)
        }
        .defaultSize(width: 1280, height: 1080)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
    }
}
