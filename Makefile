SIM_RTL = rtl/twoflop_sync.sv rtl/gray_async_fifo.sv \
          rtl/broken_binary_fifo.sv rtl/req_ack_sync.sv \
          rtl/broken_direct_bus.sv

test:        ## run the full 25-check suite (both simulators)
	python3 verification/test_p15.py

lint:        ## verilator lint all RTL
	verilator --lint-only -Wno-fatal --timing $(SIM_RTL)

verilator:   ## build + run all 5 modes on Verilator (seed 7)
	verilator --binary --quiet-build -Wno-fatal --timescale 1ns/1ps \
	    -o sim_v $(SIM_RTL) tb/tb_cdc.sv
	for m in 0 1 2 3 4 ; do obj_dir/sim_v +MODE=$$m +SEED=7 | grep CDC_RESULT ; done

icarus:      ## build + run all 5 modes on Icarus (seed 7)
	iverilog -g2012 -o sim_iv $(SIM_RTL) tb/tb_cdc.sv
	for m in 0 1 2 3 4 ; do vvp sim_iv +MODE=$$m +SEED=7 | grep CDC_RESULT ; done

clean:
	rm -rf obj_dir sim_iv
