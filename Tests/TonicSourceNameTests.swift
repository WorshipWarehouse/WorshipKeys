import Foundation
import AVFoundation
@main struct TonicSourceNameTests {
 static func main()throws {
  let base=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),sound=TestFixtures.padSound(),rack=AudioController().externalRack!
  let file=rack.libraryURL.appendingPathComponent(sound.fileName!)
  var state=try SamplerEnvelopeEdit.document(file),instrument=state["Instrument"] as! [String:Any],banks=instrument["Layers"] as! [[String:Any]]
  let template=(banks[0]["Zones"] as! [[String:Any]])[0]
  let names=(1...12).map{"Source Timbre \($0)"}
  banks[0]["Zones"]=(1...12).map {index -> [String:Any] in var z=template;z["name"]=names[index-1];z["min key"]=36;z["max key"]=47;z["min vel"]=index;z["max vel"]=index;z["min velocity"]=index;z["max velocity"]=index;return z}
  instrument["Layers"]=banks;state["Instrument"]=instrument
  let source=base.appendingPathComponent("Actual Source Names.aupreset");try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:source)
  let mapped=try rack.importPreset(source,sampleRoot:base),store=PerformanceStore()
  store.setTonicInstrument(mapped)
  assert(store.tonicVelocitySelector && store.tonicNames==names)
  store.tonicTimbre=7;assert(store.tonicLabel=="8. "+names[7])
  store.setTonicInstrument(sound);assert(store.tonicNames==[sound.name] && !store.tonicVelocitySelector)
  print("PASS tonic source names: all twelve selector names follow sampler metadata, arbitrary names retained, index labels accurate and ordinary banks use their own name")
 }
}
