import Foundation
import CoreMIDI
@main struct MIDIStartupRecoveryTests {
 static func main() {
  let input=MIDIInput();var attempts=0,errors:[String?]=[]
  input.onDevices={_,error in errors.append(error)}
  input.debugStartupFailure={attempts+=1;return attempts<=2 ? OSStatus(-50):nil}
  input.start();assert(!input.debugReady && attempts==1)
  let deadline=Date().addingTimeInterval(8)
  while !input.debugReady && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
  assert(input.debugReady && attempts>=3 && errors.first! != nil && errors.last! == nil)
  input.stop();input.debugStartupFailure={attempts+=1;return OSStatus(-50)}
  input.start();input.stop();let stopped=attempts
  let stopDeadline=Date().addingTimeInterval(1.2)
  while Date()<stopDeadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
  assert(attempts==stopped && !input.debugReady,"Stop must cancel startup recovery")
  input.debugStartupFailure=nil;input.start();assert(input.debugReady);input.stop()
  print("PASS MIDI startup: bounded timed recovery from initial failure, error cleared on success, idempotent lifecycle and no restart after Stop")
 }
}
