import Foundation

@main struct ImportedSoundNameGeneralityTests {
    static func main()throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        func escaped(_ s:String)->String {s.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"\"",with:"&quot;").replacingOccurrences(of:"<",with:"&lt;")}
        let names=["Stage EP Mk.I","B3 Drawbars 888","Glass & Felt","Strings_Ensemble-02","Café Rhodes","Ångström Bells","夜明け Pad","Piano \"Studio\"","Lower","Higher","Piano A","Default"]+(0..<24).map{String(format:"Instrument %03d - variant %02d",$0,$0*7)}
        for (index,name) in names.enumerated() {
            // An explicitly stored instrument name may legitimately be identical
            // to a role label; two zone filenames must not override it.
            let xml="<Ableton><GroupDevicePreset><Device><InstrumentGroupDevice/></Device><BranchPresets><InstrumentBranchPreset><Name Value=\"Lower\"/><DevicePresets><AbletonDevicePreset><Device><MultiSampler><UserName Value=\"\(escaped(name))\"/><Player><MultiSampleMap><SampleParts>"+["zone-C2.wav","zone-C4.wav"].map{"<MultiSamplePart><SampleRef><FileRef><Name Value=\"\($0)\"/></FileRef></SampleRef></MultiSamplePart>"}.joined()+"</SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></DevicePresets></InstrumentBranchPreset></BranchPresets></GroupDevicePreset></Ableton>"
            let ableton=try AbletonImport.inspect(Data(xml.utf8),name:"Unrelated container")
            assert(ableton.sources.count==1 && ableton.sources[0].name==name,"Explicit Ableton sound name must survive: \(name)")
            assert(ableton.sources[0].sourceLabel=="Lower")
            let filename=name+".exs"
            assert(ImportedSoundNames.file(filename)==name && ImportedSoundNames.file("C:\\Library\\"+filename)==name)
            let patch=root.appendingPathComponent("Fixture\(index).patch");try fm.createDirectory(at:patch,withIntermediateDirectories:false)
            let metadata:[String:Any]=["patch":["engineNode":["name":"Unrelated setup"]],"channels":[["Filename":"Channel.cst","Channel_name":"Higher"]]]
            try PropertyListSerialization.data(fromPropertyList:metadata,format:.binary,options:0).write(to:patch.appendingPathComponent("data.plist"))
            try TestFixtures.mainStageStrip([filename]).write(to:patch.appendingPathComponent("Channel.cst"))
            let main=try MainStagePatch.inspect(patch)
            assert(main.channels[0].soundName==name && main.channels[0].name=="Higher","MainStage must use the actual instrument filename: \(name)")
            var raw=Data(repeating:0,count:44);raw.replaceSubrange(0..<4,with:Data("CBIN".utf8))
            let envelope:[String:Any]=["schema":NordProgram.schema,"model":"ns4","decoder":["repository":"WorshipWarehouse/opennord","revision":String(repeating:"a",count:40),"license":"AGPL-3.0-or-later"],"source":["bytes":raw.base64EncodedString(),"sha256":AssetDigest.sha256(raw),"fileName":"Unrelated program.ns4p"],"program":["parsed":true,"kind":"program","name":"Unrelated setup","activeScene":"I","layers":[["kind":"piano","id":"A","enabled":true,"volume":["value":"0.0 dB"],"kbZones":"1111","pianoModelId":index+1,"pianoModelName":name]]],"parameters":[[String:Any]]()]
            let nord=try NordProgram.preview(JSONSerialization.data(withJSONObject:envelope),archiveID:UUID().uuidString)
            assert(nord.plan.document.sources[0].name==name,"Nord must use the decoded dependency name: \(name)")
        }
        print("PASS general source names: \(names.count) arbitrary names across Ableton, MainStage and Nord; exact spelling/case/Unicode/XML escaping, valid role-like instrument names, unrelated container/chain labels and internal zone boundaries")
    }
}
