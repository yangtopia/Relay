import AppKit

let path = "build/Relay.iconset"
try FileManager.default.createDirectory(atPath:path,withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.scaleBy(x: CGFloat(n)/1024,y: CGFloat(n)/1024)
        let base = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:190,yRadius:190)
        cg.setShadow(offset:CGSize(width:0,height:-16),blur:26,color:NSColor.black.withAlphaComponent(0.26).cgColor)
        NSColor.black.setFill()
        base.fill()
        cg.setShadow(offset:.zero,blur:0,color:nil)
        NSGradient(colors:[NSColor(srgbRed:0.075,green:0.135,blue:0.23,alpha:1),NSColor(srgbRed:0.025,green:0.047,blue:0.102,alpha:1)])!.draw(in:base,angle:-55)
        NSColor.white.withAlphaComponent(0.17).setStroke()
        base.lineWidth = 4
        base.stroke()
        let wave = NSBezierPath()
        for (index,h) in [94,252,454,198,342,142,74].enumerated() {
            let w:CGFloat = n < 64 ? 56 : 52
            wave.appendRoundedRect(NSRect(x:512+CGFloat(index-3)*84-w/2,y:512-CGFloat(h)/2,width:w,height:CGFloat(h)),xRadius:w/2,yRadius:w/2)
        }
        NSGradient(colors:[NSColor(srgbRed:0.15,green:0.93,blue:0.76,alpha:1),NSColor(srgbRed:0.46,green:0.8,blue:1,alpha:1),NSColor(srgbRed:0.77,green:0.55,blue:1,alpha:1)])!.draw(in:wave,angle:0)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path+"/"+name))
    }
}
