import AppKit
import Foundation
import ImageIO
guard CommandLine.arguments.count >= 2 else{fatalError("Usage: GenerateAppIcon ICONSET-DIRECTORY [iOS-APP-ICON.png]")}
let destination=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
// One 1024-point composition, scaled to each output size. The macOS icon is a rounded square
// with a drop shadow on a transparent margin; iOS masks its own corners and forbids an alpha
// channel, so that variant fills the canvas and is drawn RGB.
func draw(_ ctx:CGContext,size:Int,fullBleed:Bool){
    ctx.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
    let background=fullBleed ? CGRect(x:0,y:0,width:1024,height:1024) : CGRect(x:66,y:66,width:892,height:892)
    let outline=CGPath(roundedRect:background,cornerWidth:fullBleed ? 0:188,cornerHeight:fullBleed ? 0:188,transform:nil)
    ctx.addPath(outline)
    ctx.setFillColor(NSColor(srgbRed:18.0/255,green:18.0/255,blue:18.0/255,alpha:1).cgColor)
    ctx.fillPath()
    if !fullBleed {
        ctx.addPath(outline)
        ctx.setStrokeColor(NSColor(srgbRed:51.0/255,green:51.0/255,blue:51.0/255,alpha:1).cgColor)
        ctx.setLineWidth(5)
        ctx.strokePath()
    }
    // Original Worship Keys monogram. The same artwork appears in the toolbar.
    let blue = NSColor(srgbRed:202.0/255,green:231.0/255,blue:249.0/255,alpha:1)
    ctx.setStrokeColor(blue.cgColor)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(66)
    ctx.move(to:CGPoint(x:238,y:680))
    for point in [CGPoint(x:362,y:377),CGPoint(x:512,y:576),CGPoint(x:662,y:377),CGPoint(x:786,y:680)] {
        ctx.addLine(to:point)
    }
    ctx.strokePath()
    ctx.setFillColor(NSColor(srgbRed:124.0/255,green:194.0/255,blue:238.0/255,alpha:1).cgColor)
    ctx.fillEllipse(in:CGRect(x:485,y:679,width:54,height:54))
}
func png(_ size:Int)throws->Data {
    // An explicit size×size bitmap follows the file name on any display, where lockFocus would
    // render at the backing scale and double every dimension on a Retina screen.
    guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let context=NSGraphicsContext(bitmapImageRep:bitmap) else{fatalError("Missing graphics context")}
    NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=context
    draw(context.cgContext,size:size,fullBleed:false)
    context.flushGraphics();NSGraphicsContext.restoreGraphicsState()
    guard let data=bitmap.representation(using:.png,properties:[:]) else{fatalError("PNG encoding failed")}
    return data
}
func appIconPNG(_ size:Int)throws->Data {
    // An iOS icon is a full-bleed opaque square that the system masks, and it may carry no alpha
    // channel at all. Draw with the iconset's own compositing, then flatten the result to RGB.
    guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let context=NSGraphicsContext(bitmapImageRep:bitmap) else{fatalError("Missing graphics context")}
    NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=context
    draw(context.cgContext,size:size,fullBleed:true)
    context.flushGraphics();NSGraphicsContext.restoreGraphicsState()
    guard let drawn=bitmap.cgImage else{fatalError("Missing rendered image")}
    var pixels=[UInt8](repeating:0,count:size*size*4), rendered:CGImage?
    pixels.withUnsafeMutableBytes { raw in
        guard let flat=CGContext(data:raw.baseAddress,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{fatalError("Missing graphics context")}
        flat.draw(drawn,in:CGRect(x:0,y:0,width:size,height:size))
        rendered=flat.makeImage()
    }
    guard let image=rendered else{fatalError("Missing rendered image")}
    let data=NSMutableData()
    guard let destination=CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil) else{fatalError("PNG encoding failed")}
    CGImageDestinationAddImage(destination,image,nil)
    guard CGImageDestinationFinalize(destination) else{fatalError("PNG encoding failed")}
    return data as Data
}
for size in [16,32,128,256,512] {
    try png(size).write(to:destination.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size*2).write(to:destination.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
if CommandLine.arguments.count > 2 {
    let icon=URL(fileURLWithPath:CommandLine.arguments[2])
    try FileManager.default.createDirectory(at:icon.deletingLastPathComponent(),withIntermediateDirectories:true)
    try appIconPNG(1024).write(to:icon)
}

if CommandLine.arguments.count > 3 {
    let mark = URL(fileURLWithPath:CommandLine.arguments[3])
    try FileManager.default.createDirectory(at:mark.deletingLastPathComponent(),withIntermediateDirectories:true)
    try png(32).write(to:mark)
}
