//
//  PrompterReadiness.swift
//  Textream
//

import SwiftUI

/// Stands in for the waveform and last spoken words until the speaker starts,
/// so it needs no room of its own in the prompter controls.
struct PrompterReadinessLabel: View {
    let message: String
    var fontSize: CGFloat = 11

    var body: some View {
        Text(message)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(.yellow.opacity(0.9))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
