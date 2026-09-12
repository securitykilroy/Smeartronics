//
//  SmeartronicsApp.swift
//  Smeartronics
//
//  Created by Ric Messier on 9/11/26.
//

import SwiftUI

@main
struct SmeartronicsApp: App {
    private let hostModel = AudioUnitHostModel()

    var body: some Scene {
        WindowGroup {
            ContentView(hostModel: hostModel)
        }
    }
}
