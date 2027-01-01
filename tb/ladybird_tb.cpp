#include <unistd.h>
#include "verilated.h"
#include "verilated_vcd_c.h"
#include "Vladybird_tb.h"

#define DEFAULT_ELF_PATH "hello.riscv"
#define DEFAULT_LOG_PATH "pipeline.log"

static void usage(const char *prog) {
  fprintf(stderr,
          "Usage: %s [-t TIMEOUT] [-w VCD] [-l LOG] [ELF] [+plusargs...]\n"
          "  -t TIMEOUT  simulation timeout in ns (default: no timeout)\n"
          "  -w VCD      dump waveform to VCD\n"
          "  -l LOG      pipeline log file (default: " DEFAULT_LOG_PATH ", needs LADYBIRD_SIMULATION_LOG)\n"
          "  ELF         program to run (default: " DEFAULT_ELF_PATH ")\n",
          prog);
}

int main(int argc, char **argv, char **) {
  // Setup context, defaults, and parse command line
  Verilated::debug(0);
  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->traceEverOn(true);
  contextp->commandArgs(argc, argv);

  const char *elf_path = DEFAULT_ELF_PATH;
  const char *vcd_path = NULL;
  const char *log_path = DEFAULT_LOG_PATH;
  unsigned long long timeout = ~0ULL;
  int opt;
  while ((opt = getopt(argc, argv, "t:w:l:h")) != -1) {
    switch (opt) {
    case 't':
      timeout = strtoull(optarg, NULL, 0);
      break;
    case 'w':
      vcd_path = optarg;
      break;
    case 'l':
      log_path = optarg;
      break;
    default:
      usage(argv[0]);
      return opt == 'h' ? 0 : 1;
    }
  }
  if (optind < argc && argv[optind][0] != '+') {
    elf_path = argv[optind];
  }

  // Construct the Verilated model, from Vtop.h generated from Verilating
  const std::unique_ptr<Vladybird_tb> topp{new Vladybird_tb{contextp.get()}};
  VerilatedVcdC *tfp = NULL;

  topp->ELF_PATH = elf_path;
  topp->TIMEOUT = timeout;
  topp->LOG_FILE = log_path;

  // Generating waveform
  if (vcd_path) {
    tfp = new VerilatedVcdC;
    topp->trace(tfp, 99);
    tfp->open(vcd_path);
  }

  // Simulate until $finish
  while (!contextp->gotFinish()) {
    // Evaluate model
    topp->eval();
    // Dump trace
    if (tfp) tfp->dump(contextp->time());
    // Advance time
    contextp->timeInc(1);
  }

  if (!contextp->gotFinish()) {
    VL_DEBUG_IF(VL_PRINTF("+ Exiting without $finish; no events left\n"););
  }

  // Final model cleanup
  topp->final();
  return 0;
}
