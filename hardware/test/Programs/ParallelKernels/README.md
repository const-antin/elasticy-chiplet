# Parallel Kernels

The goal of this program is to show that Elasticy can schedule multiple different kernels without a
clear scheduling boundary. By just adding both program's instructions, we can show that execution
can overlap if one kernel is only using the right hand side of the chip and the other is using the
left side. 

