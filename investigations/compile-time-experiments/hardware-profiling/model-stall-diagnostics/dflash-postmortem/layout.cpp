#include <cstdio>
#include <cstddef>
#include <string>
#include <vector>
#define private public
#define protected public
#include "mkHybridSystemSource.h"
#include "mkHybridSystemDestination.h"
#undef private
#undef protected
#define FIELD(K,C,M,T,V) std::printf("\"%s\":{\"offset\":%zu,\"bytes\":%zu},\n",K,offsetof(C,M)+offsetof(T,V),sizeof(((T*)0)->V))
int main(){
std::printf("{\"source\":{\n");
FIELD("relocated",MOD_mkHybridSystemSource,INST_source_relocated,MOD_ConfigReg<tUInt32>,value);
std::printf("\"port\":{\"offset\":%zu,\"bytes\":%zu},\n",offsetof(MOD_mkHybridSystemSource,PORT_port),sizeof(((MOD_mkHybridSystemSource*)0)->PORT_port));
FIELD("life_state",MOD_mkHybridSystemSource,INST_source_life_state,MOD_Reg<tUInt8>,value);
FIELD("life_gen",MOD_mkHybridSystemSource,INST_source_life_gen,MOD_Reg<tUInt64>,value);
FIELD("life_admitted",MOD_mkHybridSystemSource,INST_source_life_admitted,MOD_Reg<tUInt64>,value);
FIELD("life_sent",MOD_mkHybridSystemSource,INST_source_life_sent,MOD_Reg<tUInt64>,value);
FIELD("life_granted",MOD_mkHybridSystemSource,INST_source_life_granted,MOD_Reg<tUInt64>,value);
FIELD("life_mode_epoch",MOD_mkHybridSystemSource,INST_source_life_mode_epoch,MOD_Reg<tUInt64>,value);
FIELD("active_attempt",MOD_mkHybridSystemSource,INST_source_active_attempt,MOD_Reg<tUInt8>,value);
FIELD("cancel_sent",MOD_mkHybridSystemSource,INST_source_cancel_sent,MOD_Reg<tUInt8>,value);
FIELD("close_done",MOD_mkHybridSystemSource,INST_source_close_done,MOD_Reg<tUInt8>,value);
FIELD("close_sent",MOD_mkHybridSystemSource,INST_source_close_sent,MOD_Reg<tUInt8>,value);
FIELD("endpoint_seen",MOD_mkHybridSystemSource,INST_source_endpoint_seen,MOD_Reg<tUInt8>,value);
std::printf("\"end\":0},\"destination\":{\n");
FIELD("relocated",MOD_mkHybridSystemDestination,INST_destination_relocated,MOD_ConfigReg<tUInt32>,value);
std::printf("\"port\":{\"offset\":%zu,\"bytes\":%zu},\n",offsetof(MOD_mkHybridSystemDestination,PORT_port),sizeof(((MOD_mkHybridSystemDestination*)0)->PORT_port));
FIELD("active",MOD_mkHybridSystemDestination,INST_destination_active,MOD_Reg<tUInt8>,value);
FIELD("active_epoch",MOD_mkHybridSystemDestination,INST_destination_active_epoch,MOD_Reg<tUInt64>,value);
FIELD("active_private",MOD_mkHybridSystemDestination,INST_destination_active_private,MOD_Reg<tUInt8>,value);
FIELD("management",MOD_mkHybridSystemDestination,INST_destination_management,MOD_Reg<tUInt8>,value);
FIELD("management_count",MOD_mkHybridSystemDestination,INST_destination_management_count,MOD_Reg<tUInt64>,value);
FIELD("accounting_live",MOD_mkHybridSystemDestination,INST_destination_accounting_live,MOD_Reg<tUInt8>,value);
FIELD("accounting_q",MOD_mkHybridSystemDestination,INST_destination_accounting_q,MOD_Reg<tUInt8>,value);
FIELD("accounting_r",MOD_mkHybridSystemDestination,INST_destination_accounting_r,MOD_Reg<tUInt8>,value);
FIELD("accounting_received",MOD_mkHybridSystemDestination,INST_destination_accounting_received,MOD_Reg<tUInt64>,value);
FIELD("accounting_total_granted",MOD_mkHybridSystemDestination,INST_destination_accounting_total_granted,MOD_Reg<tUInt64>,value);
FIELD("accounting_close_seen",MOD_mkHybridSystemDestination,INST_destination_accounting_close_seen,MOD_Reg<tUInt8>,value);
FIELD("accounting_close_count",MOD_mkHybridSystemDestination,INST_destination_accounting_close_count,MOD_Reg<tUInt64>,value);
FIELD("next_request",MOD_mkHybridSystemDestination,INST_destination_next_request,MOD_Reg<tUInt64>,value);
FIELD("next_response",MOD_mkHybridSystemDestination,INST_destination_next_response,MOD_Reg<tUInt64>,value);
std::printf("\"end\":0}}\n");}
