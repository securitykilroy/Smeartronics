//
//  SmeartronicsExtensionMainView.swift
//  SmeartronicsExtension
//
//  Created by Ric Messier on 9/11/26.
//

import SwiftUI

struct SmeartronicsExtensionMainView: View {
    var parameterTree: ObservableAUParameterGroup
    
    var body: some View {
        ParameterSlider(param: parameterTree.global.gain)
    }
}
