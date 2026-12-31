#if DEBUG
    import SwiftUI

    enum DemoArtwork {
        case tide, ferries, portrait

        var image: Image? {
            bitmap.map { Image(decorative: $0, scale: 1) }
        }

        private var bitmap: CGImage? {
            let height = self == .portrait ? 480 : 800
            let bounds = CGRect(x: 0, y: 0, width: 800, height: height)
            let space = CGColorSpaceCreateDeviceRGB()
            guard let paper = CGContext(data: nil, width: 800, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else {
                return nil
            }
            var seed: UInt32 = 1701
            func grain() -> CGFloat {
                seed = 1_664_525 &* seed &+ 1_013_904_223
                return CGFloat(seed >> 24) / 255
            }
            if self == .portrait {
                profiles(in: paper, grain: grain)
            } else {
                coast(in: paper, grain: grain)
            }
            // A single screen of stippled ink, stable across launches.
            let width = 640
            let dots = Data((0 ..< width * height).map { _ in UInt8(grain() * 255) })
            guard let provider = CGDataProvider(data: dots as CFData),
                  let screen = CGImage(
                      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                      decode: nil, shouldInterpolate: false, intent: .defaultIntent
                  )
            else {
                return paper.makeImage()
            }
            paper.setBlendMode(.softLight)
            paper.setAlpha(0.45)
            paper.draw(screen, in: bounds)
            return paper.makeImage()
        }

        private func coast(in paper: CGContext, grain: () -> CGFloat) {
            let blue = self == .tide
            let inks = blue ? [0x084884, 0x348FC2, 0x96CEE3, 0xF9ECCD, 0x3C97BF, 0x155AB1, 0x0B3074, 0x071429]
                : [0xEDCEA2, 0xF49D6C, 0xDB583D, 0xA93937, 0x632D3B, 0x342439, 0x181C2B, 0x10121F]
            paper.setFillColor(ink(inks[0]))
            paper.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
            paper.setFillColor(ink(blue ? 0xFFF2CF : 0xFF481E))
            paper.fillEllipse(in: blue ? CGRect(x: 160, y: 490, width: 160, height: 160)
                : CGRect(x: 278, y: 240, width: 420, height: 420))
            for layer in inks.indices.dropFirst() {
                paper.setFillColor(ink(inks[layer]))
                paper.setAlpha(blue ? 0.88 : 1)
                var drift: CGFloat = 0
                paper.move(to: .zero)
                for column in 0 ... 800 {
                    drift = drift * 0.99 + (grain() - 0.5) * (blue ? 10 : 4)
                    let offset = CGFloat(column) - 400
                    let swell = 52 * sin(offset * 0.009 + CGFloat(layer))
                    let slope: CGFloat = blue ? 0.32 : (layer.isMultiple(of: 2) ? 0.24 : -0.24)
                    let level = CGFloat(565 - layer * 66) + slope * offset + swell
                    paper.addLine(to: CGPoint(x: CGFloat(column), y: level + drift))
                }
                paper.addLine(to: CGPoint(x: 800, y: 0))
                paper.fillPath()
            }
            if blue {
                let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 28, nil)
                for (title, offset) in [("GLASS MERIDIAN", 24), ("TIDAL PRINT", 577)] {
                    let line = NSAttributedString(string: title,
                                                  attributes: [.font: font, .kern: 3, .foregroundColor: ink(0xFFF2CF)])
                    paper.textPosition = CGPoint(x: offset, y: 751)
                    CTLineDraw(CTLineCreateWithAttributedString(line), paper)
                }
            } else if let sky = paper.makeImage() {
                // Mirror the print in narrow, increasingly offset strips of water.
                paper.scaleBy(x: 1, y: -1)
                for row in 0 ..< 282 {
                    let wave = CGFloat(row)
                    let shift = (grain() - 0.5) * (wave / 2 + 8)
                    paper.saveGState()
                    paper.clip(to: CGRect(x: 0, y: wave - 282, width: 800, height: 1))
                    paper.draw(sky, in: CGRect(x: shift - 80, y: -448 + shift / 5, width: 960, height: 472))
                    paper.restoreGState()
                }
                paper.scaleBy(x: 1, y: -1)
            }
        }

        private func profiles(in paper: CGContext, grain: () -> CGFloat) {
            for column in 0 ..< 800 {
                let light = pow(sin(CGFloat(column) * .pi / 800), 2)
                paper.setFillColor(gray: 0.14 + 0.7 * light, alpha: 1)
                paper.fill(CGRect(x: column, y: 0, width: 1, height: 480))
            }
            for mirrored in [true, false] {
                paper.saveGState()
                paper.translateBy(x: mirrored ? 624 : 158, y: mirrored ? 234 : 217)
                paper.scaleBy(x: mirrored ? -1.08 : 1.52, y: mirrored ? 1.14 : 1.6)
                paper.rotate(by: mirrored ? -0.19 : 0.12)
                paper.setFillColor(gray: mirrored ? 0.19 : 0.08, alpha: 1)
                for _ in 0 ..< 400 {
                    let angle = 1.17 - grain() * 3.85
                    let size = grain() * (mirrored ? 23 : 48) + 35
                    paper.fillEllipse(in: CGRect(x: 92 * sin(angle) - 30, y: 103 * cos(angle) - 7,
                                                 width: size, height: size))
                }
                paper.fillEllipse(in: CGRect(x: -114, y: -76, width: 218, height: 208))
                paper.move(to: CGPoint(x: -300, y: -360))
                paper.addCurve(to: CGPoint(x: -70, y: -66), control1: CGPoint(x: -220, y: -58),
                               control2: CGPoint(x: -92, y: -183))
                let edge = [(-85, 24), (98, 42), (105, 12), (100, 4), (121, -35), (105, -40),
                            (109, -55), (103, -60), (106, -67), (100, -78), (94, -105), (45, -102),
                            (50, -138), (150, -188), (220, -360)]
                for (col, row) in edge {
                    paper.addLine(to: CGPoint(x: col, y: row))
                }
                paper.fillPath()
                paper.restoreGState()
            }
        }

        private func ink(_ rgb: Int) -> CGColor {
            CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
#endif
