import CoreImage.CIFilterBuiltins
import SwiftUI

struct NumberedStep: View {
    let number: Int
    let text: String
    init(_ number: Int, _ text: String) { (self.number, self.text) = (number, text) }

    var body: some View {
        HStack(spacing: 14) {
            Text("\(number)").font(.system(size: 14, weight: .bold)).foregroundStyle(Hue.plum.ink).frame(width: 30, height: 30).background(Hue.plum.tint, in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

struct QRCode: View {
    let content: String
    var label = "Code for the new device to scan"

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                .accessibilityElement().accessibilityLabel(label)
        }
    }

    private var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
