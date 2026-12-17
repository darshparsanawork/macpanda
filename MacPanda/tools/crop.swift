// usage: swift tools/crop.swift in.png out.png x y w h   (pixels, top-left origin)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
guard a.count == 7, let x = Int(a[3]), let y = Int(a[4]), let w = Int(a[5]), let h = Int(a[6]),
      let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
      let crop = img.cropping(to: CGRect(x: x, y: y, width: w, height: h)),
      let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { print("usage: crop in out x y w h"); exit(1) }
CGImageDestinationAddImage(dst, crop, nil)
exit(CGImageDestinationFinalize(dst) ? 0 : 1)
