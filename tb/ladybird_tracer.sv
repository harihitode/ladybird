`timescale 1 ns / 1 ps

`include "../src/ladybird_config.svh"
`include "../src/ladybird_riscv_helper.svh"

// Pipeline tracer (simulation only)
// Kanata format compatible
//
// Roughly speaking, the core's stages are IF -> ID -> EX -> MEM -> WB
// The log marks the starting point of the stages at each first_cycle_* is high.
module ladybird_tracer
  import ladybird_config::*;
  import ladybird_riscv_helper::*;
  (
   input logic  clk,
   input string LOG_FILE
   );

  localparam N_RMPT = 2**RMPT_W;

  typedef struct {
    longint unsigned id;
    logic [XLEN-1:0] pc;
  } log_slot_t;

  int              log_fd;
  longint unsigned log_next_id;
  longint unsigned log_retire_id;
  logic            log_IF_valid;
  log_slot_t       log_IF, log_ID, log_EX, log_MEM, log_WB, log_retire;
  longint unsigned log_rmpt_id [N_RMPT]; // instruction ID of each remap table entry
  longint unsigned log_cycle; // cycles from the last written cycle to this cycle

  // stage starts in this cycle (entered at the previous edge)
  logic            first_cycle_IF, first_cycle_ID, first_cycle_EX, first_cycle_MEM, first_cycle_WB;
  // the instruction enters the stage / is flushed at this edge (handshakes)
  // WB is a special that has no previous edge, because the WB's start is detected at this cycle only.
  logic            enter_IF, enter_ID, flush_ID, enter_EX, enter_MEM, enter_WB, to_retire;
  // flushed at the previous edge
  logic            flushed_IF, flushed_ID;
  longint unsigned flushed_IF_id, flushed_ID_id;

  initial begin
    log_fd = $fopen(LOG_FILE, "w");
    if (log_fd == 0) begin
      $display("TRACER: cannot open %s", LOG_FILE);
      $finish;
    end
    $fwrite(log_fd, "Kanata\t0004\nC=\t0\n");
    log_retire_id = 0;
    log_cycle = 0;
  end

  final begin
    if (log_fd != 0) begin
      if (log_cycle != 0) $fwrite(log_fd, "C\t%0d\n", log_cycle);
      $fclose(log_fd);
    end
  end

  function automatic void log_check(input string stage, input log_slot_t slot, input logic [XLEN-1:0] stage_pc);
    if (slot.pc != stage_pc) begin
      $display("TRACER: %s pc mismatch (id %0d: log %08x, pipeline %08x)", stage, slot.id, slot.pc, stage_pc);
    end
  endfunction

  always_comb begin
    if (CORE.nrst) begin
      to_retire = CORE.commit_q.valid;
      first_cycle_WB = CORE.commit_d.valid;
      enter_WB = CORE.exec_q.valid && CORE.mx_ready;
      enter_MEM = CORE.d_fetch_q.valid && CORE.ex_ready;
      enter_EX = CORE.i_fetch_q.valid && CORE.df_ready;
      enter_ID = CORE.ifu_o_valid && CORE.if_ready;
      flush_ID = CORE.i_fetch_q.valid && !CORE.df_ready && CORE.redirect_valid;
      enter_IF = (CORE.ifu_i_valid && CORE.ifu_i_ready) || CORE.redirect_valid;
    end else begin
      to_retire = '0;
      first_cycle_WB = '0;
      enter_WB = '0;
      enter_MEM = '0;
      enter_EX = '0;
      enter_ID = '0;
      flush_ID = '0;
      enter_IF = '0;
    end
  end

  // operand dependencies of the instruction in ID: producer of each source operand
  // (all older instructions have their remap table entries)
  logic            dep_valid [2];
  longint unsigned dep_id [2];
  always_comb begin
    logic [4:0]        rs;
    logic [RMPT_W-1:0] idx;
    idx = '0;
    for (int s = 0; s < 2; s++) begin
      dep_valid[s] = '0;
      dep_id[s] = 0;
      rs = (s == 0) ? CORE.i_fetch_q.inst[19:15] : CORE.i_fetch_q.inst[24:20];
      if (!CORE.redirect_valid &&
          ((s == 0) ? riscv_src1_is_reg(CORE.i_fetch_q.inst) : riscv_src2_is_reg(CORE.i_fetch_q.inst))) begin
        for (int k = 0; k < N_RMPT; k++) begin
          idx = CORE.remap_table_head - RMPT_W'(1) - RMPT_W'(k);
          if (!dep_valid[s] && CORE.remap_table_q[idx].valid && !CORE.remap_table_invalidated[idx] &&
              CORE.remap_table_q[idx].vreg == rs) begin
            dep_valid[s] = '1;
            dep_id[s] = log_rmpt_id[idx];
          end
        end
      end
    end
  end

  // event flags
  logic            log_event;   // any event is written for this cycle
  logic            log_retired;  // an instruction retires in this cycle
  longint unsigned log_flush_retire_id; // retire ID written for flushed instructions
  always_comb begin
    log_event = to_retire || first_cycle_WB || first_cycle_MEM || first_cycle_EX ||
                first_cycle_ID || first_cycle_IF || flushed_ID || flushed_IF;
    log_retired = to_retire && !CORE.commit_q.invalidate;
    // flushed instructions after a retire in the same cycle get the next ID
    log_flush_retire_id = log_retire_id + (log_retired ? 1 : 0);
  end

  always @(posedge clk) begin
    // LOGGING BODY
    // Advance the log cycle if any event happens.
    if (log_event) begin
      if (log_cycle != 0) $fwrite(log_fd, "C\t%0d\n", log_cycle);
      log_cycle <= 1;  // the next cycle is one cycle after this cycle
    end else begin
      log_cycle <= log_cycle + 1;  // count the no-event cycle
    end

    // [WB -> retire / flush]
    if (to_retire) begin
      if (CORE.commit_q.invalidate) begin
        $fwrite(log_fd, "R\t%0d\t%0d\t1\n", log_retire.id, log_retire_id);
      end else begin
        $fwrite(log_fd, "L\t%0d\t1\tnext %08x rs1 %08x rs2 %08x rd %08x (rtc %0d)\n",
                log_retire.id, CORE.commit_q.npc, CORE.commit_q.rs1_data, CORE.commit_q.rs2_data,
                CORE.commit_q.rd_data, CORE.rtc);
        $fwrite(log_fd, "R\t%0d\t%0d\t0\n", log_retire.id, log_retire_id);
      end
    end
    // [MEM -> WB]
    if (first_cycle_WB) begin
      $fwrite(log_fd, "S\t%0d\t0\tWB\n", log_WB.id);
    end
    // [EX -> MEM]
    if (first_cycle_MEM) begin
      $fwrite(log_fd, "S\t%0d\t0\tMEM\n", log_MEM.id);
    end
    // [ID -> EX]
    if (first_cycle_EX) begin
      $fwrite(log_fd, "S\t%0d\t0\tEX\n", log_EX.id);
    end
    // The instruction in ID was flushed by PC-redirection.
    if (flushed_ID) begin
      $fwrite(log_fd, "R\t%0d\t%0d\t1\n", flushed_ID_id, log_flush_retire_id);
    end
    // [IF -> ID]
    // (record operand dependencies)
    if (first_cycle_ID) begin
      $fwrite(log_fd, "L\t%0d\t0\t%s\n", log_ID.id, riscv_disas(CORE.i_fetch_q.inst, CORE.i_fetch_q.pc));
      for (int s = 0; s < 2; s++) begin
        if (dep_valid[s]) $fwrite(log_fd, "W\t%0d\t%0d\t0\n", log_ID.id, dep_id[s]);
      end
      $fwrite(log_fd, "S\t%0d\t0\tID\n", log_ID.id);
    end
    // The waiting request in IF was flushed by PC-redirection.
    if (flushed_IF) begin
      $fwrite(log_fd, "R\t%0d\t%0d\t1\n", flushed_IF_id, log_flush_retire_id);
    end
    // [IF entry]
    if (first_cycle_IF) begin
      $fwrite(log_fd, "I\t%0d\t%0d\t0\n", log_IF.id, log_IF.id);
      $fwrite(log_fd, "L\t%0d\t0\t%08x: \n", log_IF.id, log_IF.pc);
      $fwrite(log_fd, "S\t%0d\t0\tIF\n", log_IF.id);
    end
    if (log_retired) log_retire_id <= log_retire_id + 1;  // count up the next retire ID
  end

  always_ff @(posedge clk) begin
    if (~CORE.nrst) begin
      log_retire <= '{default:'0};
      log_WB <= '{default:'0};
      log_MEM <= '{default:'0};
      log_rmpt_id <= '{default:0};
      first_cycle_MEM <= '0;
      first_cycle_EX <= '0;
      first_cycle_ID <= '0;
      first_cycle_IF <= '0;
      flushed_IF <= 0;
      flushed_IF_id <= 0;
      flushed_ID <= 0;
      flushed_ID_id <= 0;
      log_EX <= '{default:'0};
      log_ID <= '{default:'0};
      log_next_id <= 0;
      log_IF <= '{default:'0};
      log_IF_valid <= '0;
    end else begin
      // commit_q retires
      if (to_retire) begin
        log_check("retire", log_retire, CORE.commit_q.pc);
      end
      // memory_q -> commit_q (WB lasts one cycle)
      if (first_cycle_WB) begin
        log_check("WB", log_WB, CORE.memory_q.pc);
        log_retire <= log_WB;
      end
      // exec_q -> memory_q
      if (enter_WB) begin
        log_check("MEM", log_MEM, CORE.exec_q.pc);
        log_WB <= log_MEM;
      end
      // d_fetch_q -> exec_q
      if (enter_MEM) begin
        log_check("EX", log_EX, CORE.d_fetch_q.pc);
        log_MEM <= log_EX;
      end
      first_cycle_MEM <= enter_MEM;
      // i_fetch_q -> d_fetch_q
      if (enter_EX) begin
        log_check("ID", log_ID, CORE.i_fetch_q.pc);
        log_EX <= log_ID;
        // remap table allocation
        if (riscv_dst_is_reg(CORE.i_fetch_q.inst)) begin
          log_rmpt_id[CORE.remap_table_head] <= log_ID.id;
        end
      end
      first_cycle_EX <= enter_EX;
      // i_fetch_q is cleared
      flushed_ID <= flush_ID;
      flushed_ID_id <= log_ID.id;
      // IFU -> i_fetch_q
      if (enter_ID) begin
        log_check("IF", log_IF, CORE.ifu_o_pc);
        log_ID <= log_IF;
      end
      first_cycle_ID <= enter_ID;
      // IFU takes a PC (the waiting request is replaced on PC-redirection)
      if (enter_IF) begin
        log_IF <= '{id: log_next_id, pc: CORE.npc};
        log_next_id <= log_next_id + 1;  // count up the next allocation ID
      end
      first_cycle_IF <= enter_IF;
      flushed_IF <= enter_IF && log_IF_valid && !enter_ID;
      flushed_IF_id <= log_IF.id;
      log_IF_valid <= enter_IF || (log_IF_valid && !enter_ID);
    end
  end

endmodule
