import Foundation
@main struct TonicEnvelopeTests {
 static func main()throws {
  let store=PerformanceStore(),original=TestFixtures.padSound(),rack=store.audio.externalRack!
  let file=rack.libraryURL.appendingPathComponent(original.fileName!)
  let bytes=try Data(contentsOf:file),state=try SamplerEnvelopeEdit.document(file)
  let prepared=try SamplerEnvelopeEdit.tonicPlayback(state)
  func times(_ state:[String:Any])->[(Int,Double)] {
   let instrument=state["Instrument"] as! [String:Any],banks=instrument["Layers"] as! [[String:Any]]
   return banks.flatMap{($0["Envelopes"] as! [[String:Any]]).flatMap{($0["Stages"] as! [[String:Any]]).compactMap{stage -> (Int,Double)? in guard let id=stage["stage"] as? Int,let time=stage["time"] as? Double else{return nil};return(id,time)}}}
  }
  assert(times(prepared).contains{$0.0==1 && abs($0.1-0.02)<0.00001})
  assert(times(prepared).contains{$0.0==5 && abs($0.1-0.05)<0.00001})
  assert((state["file-references"] as! NSDictionary)==(prepared["file-references"] as! NSDictionary))
  assert(tryEqualFile(file,bytes))
  var malformed=state;malformed["Instrument"]=["Layers":[]]
  do {_ = try SamplerEnvelopeEdit.tonicPlayback(malformed);fatalError("Empty envelopes accepted")}catch{}
  store.setlist=TestFixtures.setlist();try store.audio.prepareOffline();store.start();store.setTonicInstrument(original)
  store.tonicVoicing = .open;store.tonicCrossover=0.05;store.toggleTonic(0)
  let branches=rack.debugBranchStates(15);assert(branches.count==ExternalInstrumentRack.tonicBankCount)
  assert(branches.allSatisfy{times($0).contains{$0.0==1 && abs($0.1-0.02)<0.00001}})
  var chord:[Float]=[]
  for _ in 0..<40 {_ = try store.audio.offlineBlock()}
  for _ in 0..<80 {
   let block = try store.audio.offlineBlock()
   chord.append(contentsOf: UnsafeBufferPointer(start:block.floatChannelData![0], count:Int(block.frameLength)))
  }
  for frequency in [65.4065,97.9989,130.813] {
   var real=0.0,imag=0.0
   for (frame,value) in chord.enumerated() {
    let phase=Double(frame)*2*Double.pi*frequency/48000
    real += Double(value)*cos(phase);imag += Double(value)*sin(phase)
   }
   assert(hypot(real,imag)/Double(chord.count)>0.00005,"Expected an audible chord tone at \(frequency) Hz")
  }
  store.selectTonicRoot(7);for _ in 0..<100 {_ = try store.audio.offlineBlock()}
  assert(tryEqualFile(file,bytes));store.panic()
  print("PASS tonic envelopes: transient short attack/release, three prepared sampler banks, unchanged source preset and references, malformed envelope refusal")
 }
 static func tryEqualFile(_ url:URL,_ bytes:Data)->Bool {(try? Data(contentsOf:url))==bytes}
}
