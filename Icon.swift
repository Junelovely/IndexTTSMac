import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let side = size*scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)!
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x:CGFloat(side)/1024,y:CGFloat(side)/1024)
        let tile = NSBezierPath(roundedRect:NSRect(x:84,y:84,width:856,height:856),xRadius:202,yRadius:202)
        let gradient = NSGradient(colors:[NSColor(srgbRed:0.04,green:0.68,blue:0.7,alpha:1),
                                          NSColor(srgbRed:0.02,green:0.19,blue:0.32,alpha:1)])!
        gradient.draw(in:tile,angle:-68)
        let bars: [CGFloat] = [112,262,420,212,534,340,156]
        for (index,height) in bars.enumerated() {
            let x = CGFloat(index-3)*88+512
            let path = NSBezierPath(roundedRect:NSRect(x:x-28,y:512-height/2,width:56,height:height),xRadius:28,yRadius:28)
            (index == 4 ? NSColor(srgbRed:0.59,green:1,blue:0.85,alpha:1) : .white).setFill()
            path.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(name))
    }
}
