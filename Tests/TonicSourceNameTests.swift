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
  try store.audio.prepareOffline()
  store.start()
  defer { store.stopAudio() }
  store.tonicVoicing = .rootOnly
  store.tonicCrossover = 4
  store.toggleTonic(0)
  for _ in 0..<40 { _ = try store.audio.offlineBlock() }
  let liveRack = store.audio.externalRack!
  let generation = liveRack.graphGeneration
  let before = liveRack.debugTonicLevels
  store.tonicTimbre = 8
  assert(before.contains(1) && liveRack.debugTonicLevels == before, "Timbre selection must preserve the outgoing level")
  assert(liveRack.debugNoteIntentCount(15) == 2 && liveRack.debugTonicPitches == [36] && liveRack.debugTonicVelocity == 9)
  assert(liveRack.graphGeneration == generation, "Same-instrument timbre changes must not reload the graph")
  store.setTonicInstrument(sound);assert(store.tonicNames==[sound.name] && !store.tonicVelocitySelector)
  print("PASS tonic source names: all twelve selector names follow sampler metadata, arbitrary names retained, index labels accurate and ordinary banks use their own name")
 }
}
