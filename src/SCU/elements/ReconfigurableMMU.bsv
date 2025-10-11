typedef 4 RECONFIGURABLE_MMU_META_NODES;

interface MMUConfigStorage;
    // Returns prior configuration for units, and stores the current one.
    method MMUConfiguration getConfig(StreamID sid);
    method MMUConfiguration storeConfig(StreamID old_sid, MMUConfiguration)
endinterface 

interface ReconfigurableMMU;
    method Action configure(StreamID sid);
endinterface

typedef struct {

} SomeReconfigurableMMUState;

typedef union tagged {
    void Tag_Idle;
    SomeReconfigurableMMUState Tag_Snapshot;
} ReconfigurableMMUState

module mkReconfigurableMMU#(
    Vector#(NUM_INPUTS, InputAdapter_IFC) inputs, 
    Vector#(NUM_OUTPUTS, Put#(ChannelMessage)) outputs,
    MMUConfigStorage configs
) (ReconfigurableMMU);
    
    Vector#(2, Wire#(Tile)) inputs_to_alu;
    Wire#(Opcode) opcode_to_alu;
    Wire#(Tile) from_alu;

    function toGet(x) = x.get;

    PipelineFIFO#(ChannelMessage) mmu_to_special <- mkPipelineFIFO;
    let mmu <- mkBinaryMap(
        inputs_to_alu,
        opcode_to_alu,
        from_alu,
        map(toGet, inputs),
        toPut(mmu_to_special)
    );

    PipelineFIFO#(ChannelMessage) meta_to_scalar <- mkPipelineFIFO;
    let meta_unit <- mkMetaUnit(
        mmu_to_special,
        meta_to_scalar
    );

    PipelineFIFO#(ChannelMessage) scalar_to_out <- mkPipelineFIFO;
    let scalar_unit <- mkScalarUnit(
        meta_to_scalar,
        scalar_to_out 
    );

    function conf_input(x, in) = in.configure(x)

    method Action configure(StreamID new_sid);
        let configuration <- mmu.getConfig(new_sid);
        let old_config_mmu <- mmu.configure(configuration.mmu);
        let old_config_met <- meta_unit.configure(configuration.meta);
        let old_config_sca <- scalar_unit.configure(configuration.scalar);
        let old_configuration = MMUConfiguration {
            mmu: old_config_mmu,
            meta: old_config_met, 
            scalar: old_config_sca
        };
        let new_config configs.storeConfig(sid, old_configuration);
        map(conf_input(sid), inputs);
    endmethod 
endmodule 