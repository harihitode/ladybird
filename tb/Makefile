PACKAGES=ladybird_config.svh ladybird_riscv_helper.svh
INTERFACE=ladybird_axi_interface
TOP=ladybird_tb
OBJDIR=build
ELF?=./hello.riscv
VDEF=-DLADYBIRD_SIMULATION -DLADYBIRD_SIMULATION_HTIF
TIMEOUT?=2147483647
WAVE?=0
LOG?=0
LOGFILE?=./pipeline.log

ifeq ($(WAVE), 1)
VCDFILE="./wave.vcd"
else
VCDFILE=
endif

ifeq ($(LOG), 1)
VDEF+=-DLADYBIRD_SIMULATION_LOG
LOGARG=-l $(LOGFILE)
else
LOGARG=
endif

.PHONY: all wave clean

all:
	verilator -Wall $(VDEF) --timing --cc --exe $(TOP).cpp -I../src $(PACKAGES) $(INTERFACE) --trace --trace --trace-params --trace-structs --trace-underscore --top-module $(TOP) $(TOP).sv
	cd obj_dir; make -j --silent -f V$(TOP).mk V$(TOP)
	cd obj_dir; ./V$(TOP) -t $(TIMEOUT) $(if $(VCDFILE),-w $(VCDFILE)) $(LOGARG) ../$(ELF)

wave:
	gtkwave ./obj_dir/wave.vcd

clean:
	$(RM) -rf obj_dir
