import AVFoundation

/// An ordered audio processing graph. Fan-out shares one input signal; it never creates MIDI/sample voices.
final class ImportedAudioGraph {
    let input=AVAudioMixerNode()
    let output=AVAudioMixerNode()
    private(set) var nodes:[AVAudioNode]=[]
    private var effects:[AVAudioUnitEffect]=[]
    private struct Split {var graphs:[ImportedAudioGraph];var outputs:[AVAudioMixerNode]}
    private var splits:[Split]=[]
    let topology:String
    init(engine:AVAudioEngine,rack:ImportedRack,format:AVAudioFormat,tempo:Float) {
        topology=rack.audioTopology
        func attach(_ node:AVAudioNode){engine.attach(node);nodes.append(node)}
        attach(input);attach(output)
        var previous:AVAudioNode=input
        let stages=rack.audioRacks ?? []
        splits=stages.map{_ in Split(graphs:[],outputs:[])}
        for index in 0...rack.effects.count {
            for (stageIndex,stage) in stages.enumerated() where stage.beforeEffect == index {
                let sum=AVAudioMixerNode();attach(sum)
                var points:[AVAudioConnectionPoint]=[]
                for branch in stage.branches {
                    let graph=ImportedAudioGraph(engine:engine,rack:branch.rack,format:format,tempo:tempo)
                    nodes += graph.nodes
                    let level=AVAudioMixerNode();attach(level)
                    engine.connect(graph.output,to:level,format:format)
                    engine.connect(level,to:sum,format:format)
                    points.append(AVAudioConnectionPoint(node:graph.input,bus:0))
                    splits[stageIndex].graphs.append(graph);splits[stageIndex].outputs.append(level)
                }
                // Repeated single-destination connects would silently replace previous branches.
                engine.connect(previous,to:points,fromBus:0,format:format)
                previous=sum
            }
            if index<rack.effects.count {
                let effect=BuiltinEffectUnit.make();attach(effect);effects.append(effect)
                let fx=rack.effects[index]
                (effect.auAudioUnit as? BuiltinEffectUnit)?.configure(slot:0,kind:fx.kind,enabled:fx.enabled,values:fx.renderValues,tempo:tempo,delay:fx.playbackDelay)
                engine.connect(previous,to:effect,format:format);previous=effect
            }
        }
        engine.connect(previous,to:output,format:format)
        configure(rack,tempo:tempo)
    }
    func configure(_ rack:ImportedRack,tempo:Float) {
        for (i,unit) in effects.enumerated() where rack.effects.indices.contains(i) {let fx=rack.effects[i];(unit.auAudioUnit as? BuiltinEffectUnit)?.configure(slot:0,kind:fx.kind,enabled:fx.enabled,values:fx.renderValues,tempo:tempo,delay:fx.playbackDelay)}
        for (i,split) in splits.enumerated() {
            guard let stages=rack.audioRacks,stages.indices.contains(i) else{continue}
            for (j,graph) in split.graphs.enumerated() where stages[i].branches.indices.contains(j) {
                let branch=stages[i].branches[j];graph.configure(branch.rack,tempo:tempo)
                split.outputs[j].pan=branch.pan;split.outputs[j].outputVolume=branch.enabled ? 1:0
            }
        }
    }
    func reset(){for node in nodes {if let effect=node as? AVAudioUnitEffect {effect.auAudioUnit.reset()}}}
}

/// Control-thread-owned shared bus graph. Processors are instantiated once per
/// stage; independent strip send mixers live with their source voice instead.
final class SharedAudioGraph {
    struct Stage {let chain:ImportedAudioGraph;let level:AVAudioMixerNode;let main:AVAudioMixerNode}
    let output=AVAudioMixerNode()
    let topology:String
    private(set) var nodes:[AVAudioNode]=[]
    private(set) var stages:[UUID:Stage]=[:]
    private var links:[String:AVAudioMixerNode]=[:]
    init(engine:AVAudioEngine,plan:SharedProcessingGraphPlan,format:AVAudioFormat,tempo:Float) {
        topology=plan.topology
        func attach(_ node:AVAudioNode){engine.attach(node);nodes.append(node)}
        attach(output)
        for source in plan.stages {
            let chain=ImportedAudioGraph(engine:engine,rack:source.rack,format:format,tempo:tempo)
            nodes += chain.nodes
            let level=AVAudioMixerNode(),main=AVAudioMixerNode();attach(level);attach(main)
            engine.connect(chain.output,to:level,format:format)
            engine.connect(main,to:output,format:format)
            stages[source.id]=Stage(chain:chain,level:level,main:main)
        }
        for source in plan.stages {
            let stage=stages[source.id]!
            var points=[AVAudioConnectionPoint(node:stage.main,bus:0)]
            for link in plan.connections where link.fromStageID==source.id {
                let send=AVAudioMixerNode();attach(send)
                engine.connect(send,to:stages[link.toStageID]!.chain.input,format:format)
                points.append(AVAudioConnectionPoint(node:send,bus:0));links[Self.key(link)]=send
            }
            engine.connect(stage.level,to:points,fromBus:0,format:format)
        }
        configure(plan,tempo:tempo)
    }
    private static func key(_ link:SharedProcessingGraphPlan.Connection)->String {link.fromStageID.uuidString+link.toStageID.uuidString}
    func configure(_ plan:SharedProcessingGraphPlan,tempo:Float) {
        for source in plan.stages {
            guard let stage=stages[source.id] else{continue}
            stage.chain.configure(source.rack,tempo:tempo)
        }
        restoreLevels(plan)
    }
    func restoreLevels(_ plan:SharedProcessingGraphPlan) {
        for source in plan.stages {
            guard let stage=stages[source.id] else{continue}
            stage.level.outputVolume=source.returnLevel;stage.main.outputVolume=source.mainOutput==false ? 0:1
        }
        for link in plan.connections {links[Self.key(link)]?.outputVolume=link.level}
        output.outputVolume=1
    }
    func reset(){for stage in stages.values {stage.chain.reset()}}
}
