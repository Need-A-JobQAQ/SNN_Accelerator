"""验证原snn_top的ROM输入、十步调度和全部定点结果；临时向量自动清理。"""
import importlib.util
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parent
TOP = ROOT.parents[1]
IV = Path(r"D:\Me\study\CPU\my_risc-v\iverilog\iverilog\iverilog\bin")


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run(args, cwd, name):
    result = subprocess.run([str(x) for x in args], cwd=cwd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors="replace", timeout=600)
    profile = "delayed_" if "--delay" in sys.argv else "normal_"
    (ROOT / ("original_top_" + profile + name + ".log")).write_text(result.stdout, encoding="utf-8")
    if result.returncode or re.search(r"FATAL:|\*\* (?:Fatal|Error):", result.stdout):
        raise RuntimeError("exit=%d\n" % result.returncode + result.stdout[-5000:])
    if "simulation" in name and not re.search(r"PASS|SIM_PASS", result.stdout):
        raise RuntimeError("Simulation ended without a PASS marker: " + name)
    print(result.stdout[-1600:], flush=True)


def main():
    with tempfile.TemporaryDirectory(prefix="snn_original_top_") as directory:
        work = Path(directory)
        reference = load("generate_reference")
        reference.ROOT = work
        reference.TOP = work
        shutil.copy2(TOP / "ncars_conv_maxpool_current.sv", work)
        reference.main()
        ip = load("make_ip_sim")
        ip.ROOT = work
        ip.TOP = work
        ip_path = ip.generate()
        source = (ROOT / "ncars_network_tb.sv").read_text(encoding="utf-8")
        source = source.replace("dut.u_backend.step_reg", "dut.cu_current_time_step_t")
        source = source.replace("dut.u_backend.u_hidden", "dut.gen_multicore_conv_lif.u_conv_lif_sparse_multicore")
        aliases = {
            "hidden_start": "conv_lif_actual_enable_r", "hidden_done": "conv_lif_spikes_valid",
            "hidden_spikes": "conv_lif_output_spikes", "fc_valid": "neuron_currents_valid",
            "fc_currents": "neuron_currents", "output_spikes": "lif_output_spikes",
            "u_output": "u_lif_neuron_layer", "fifo_overflow": "conv_lif_core_fifo_overflow",
            "state_reg": "u_control_unit.current_state_reg",
        }
        for old, new in aliases.items():
            source = source.replace("dut.u_backend." + old, "dut." + new)
        source = re.sub(r"    `ifdef NCARS_BACKEND_ONLY\n    ncars_backend_fixture.*?o_max_spike_count\(max_count\)\);",
                        """    snn_top dut(.clk(clk), .rst_n(rst_n),
        .i_start_new_image_processing(sample_start), .o_predicted_label(pred_label));
    assign pred_valid=dut.output_prediction_valid;
    assign step_done=dut.lif_spikes_valid;
    assign max_count=dut.output_max_spike_count;
    assign sample_ready=!dut.cu_snn_core_busy;
    wire [51:0] flat_fc_currents_w=dut.neuron_currents;
    integer accepted_steps=0,loads=0,starts=0,overlap=0,requests=0;
    reg [1023:0] locked_on,locked_off;
    always @(posedge clk) begin
        if(sample_start) requests=0;
        else if(rst_n && dut.img_loader_bram_ena) begin
            if(dut.img_loader_bram_addr!==requests[8:0] || requests>=320)
                $fatal(1,"ROM address sequence got=%0d expected=%0d",dut.img_loader_bram_addr,requests);
            requests=requests+1;
        end
    end
    `ifdef INPUT_DELAY
    initial begin
        wait(accepted_steps==41); @(negedge clk);
        force dut.input_load_start_reg=0;
        repeat(2000) @(negedge clk);
        if(!dut.frontend_issue_pending_reg) $fatal(1,"missing pending issue permission");
        release dut.input_load_start_reg;
        dut.input_load_start_reg=1;
        @(negedge clk);dut.input_load_start_reg=0;
        $display("DELAY_PASS pending permission survived delayed input");
    end
    `endif
    always @(posedge clk) if(rst_n&&!sample_start) begin
        if(dut.sample_run_start_w) starts=starts+1;
        if(dut.img_loader_load_done) loads=loads+1;
        if(dut.conv_layer_actual_start_r) begin
            if(dut.loaded_image_bits_w[2047:1024]!==on_mem[sample*10+accepted_steps%10] ||
               dut.loaded_image_bits_w[1023:0]!==off_mem[sample*10+accepted_steps%10])
                $fatal(1,"input ordering sample=%0d accepted=%0d",sample,accepted_steps);
            accepted_cycle[sample*10+accepted_steps%10]=cycle;
            locked_on=dut.loaded_image_bits_w[2047:1024];
            locked_off=dut.loaded_image_bits_w[1023:0];
            accepted_steps=accepted_steps+1;
        end
        if(dut.conv_layer_busy_r && !dut.conv_layer_actual_start_r &&
           (dut.g_onoff_frontend.u_conv.u_shared_event_controller.input_on_reg!==locked_on ||
            dut.g_onoff_frontend.u_conv.u_shared_event_controller.input_off_reg!==locked_off))
            $fatal(1,"locked input overwritten");
        if(dut.img_loader_loading_busy && dut.conv_layer_busy_r) overlap=overlap+1;
        if(dut.fifo_overflow || dut.block_fifo_overflow) $fatal(1,"system FIFO overflow aer=%b block=%b",dut.fifo_overflow,dut.block_fifo_overflow);
    end
""", source, flags=re.S)
        begin = source.index("            wait(sample_ready);@(negedge clk);sample_start=1;")
        end = source.index("            wait(pred_valid);#1;", begin)
        source = source[:begin] + """            wait(sample_ready);@(negedge clk);
            for(t=0;t<10;t=t+1) begin
                for(integer w=0;w<16;w=w+1) begin
                    dut.u_image_bram.mem[t*32+w]=on_mem[sample*10+t] >> ((15-w)*64);
                    dut.u_image_bram.mem[t*32+16+w]=off_mem[sample*10+t] >> ((15-w)*64);
                end
            end
            sample_start=1;
            @(negedge clk);sample_start=0;
""" + source[end:]
        source = source.replace('if(step_checks!=(sample+1)*10)',
                                'if(requests!=320) $fatal(1,"wrong ROM request count");\n            if(step_checks!=(sample+1)*10)')
        source = source.replace('$display("PASS samples=',
            'if(loads!=NSAMPLES*10 || accepted_steps!=NSAMPLES*10 || starts!=NSAMPLES || overlap==0) '
            '$fatal(1,"input counts loads=%0d accepted=%0d starts=%0d overlap=%0d",loads,accepted_steps,starts,overlap);\n'
            '        $display("INPUT_PASS loads=%0d accepted=%0d sample_starts=%0d overlap=%0d",loads,accepted_steps,starts,overlap);\n'
            '        $display("PASS samples=')
        source = source.replace("dut.neuron_currents[c*26+:26]", "flat_fc_currents_w[c*26+:26]")
        source += """
// 本地仿真专用两拍ROM模型；Vivado中使用photo_input IP。
module photo_input(input wire clka,ena,input wire [8:0] addra,output reg [63:0] douta);
    reg [63:0] mem[0:319];
    reg [63:0] pipe0;
    always @(posedge clka) begin
        if(ena) pipe0<=mem[addra];
        douta<=pipe0;
    end
endmodule
"""
        tb = work / "original_top_tb.sv"
        tb.write_text(source, encoding="utf-8")
        (ROOT / "original_top_tb.sv").write_text(source, encoding="utf-8")
        files = ["snn_top.sv", "image_loader.sv", "control_unit.v", "event_driven_conv_top.sv",
                 "shared_event_controller.sv", "conv_channel_pe.sv", "spike_event_scanner.v",
                 "bitmap_to_addr_stream.v", "sparse_signed_maxpool2x2_4ch.sv",
                 "conv_current_pingpong_buffer_4ch.sv", "simple_dual_port_ram.v",
                 "conv_lif_sparse_multicore.v", "conv_lif_sparse_core.v", "aer_event_fifo.v",
                 "aer_event_arbiter.v", "aer_to_block_mask_packer.v", "block_aer_linear_layer.v",
                 "lif_neuron_layer.v", "lif_neuron_cell.v", "output_logic.sv", "block_event_fifo.v"]
        sources = [tb, ip_path] + [TOP / name for name in files]
        if "--modelsim" in sys.argv:
            ms = Path(r"D:\Me\software\quartusll\altera\modelsim_ase\win32aloem")
            run([ms / "vlib.exe", work / "work"], work, "library")
            defines = ["+define+INPUT_DELAY"] if "--delay" in sys.argv else []
            run([ms / "vlog.exe", "-sv", "+incdir+" + str(work)] + defines + sources, work, "ms_compile")
            run([ms / "vsim.exe", "-c", "-onfinish", "stop", "-voptargs=+acc",
                 "ncars_network_tb", "-do", "run -all; quit -f"], work, "ms_simulation")
        else:
            defines = ["-DINPUT_DELAY"] if "--delay" in sys.argv else []
            run([IV / "iverilog.exe", "-g2012", "-s", "ncars_network_tb", "-I", work] + defines + [
                 "-o", work / "sim.out"] + sources, work, "compile")
            run([IV / "vvp.exe", work / "sim.out"], work, "simulation")
        shutil.copy2(work / "network_cycles.csv", ROOT / "original_top_cycles.csv")
        shutil.copy2(work / "original_top_tb.sv", ROOT / "original_top_tb.sv")
        shutil.copy2(work / "ncars_network.vcd", ROOT / "original_top.vcd")
        if "--regression" in sys.argv:
            jobs = [
                ("loader", "image_loader_legacy_tb", [ROOT / "image_loader_legacy_tb.sv", TOP / "image_loader.sv"]),
                ("lif", "lif_tb", [ROOT / "lif_tb.sv"] + [TOP / n for n in
                 ["conv_lif_sparse_core.v", "conv_lif_sparse_multicore.v", "aer_event_fifo.v",
                  "aer_event_arbiter.v", "bitmap_to_addr_stream.v", "simple_dual_port_ram.v"]]),
                ("fc", "fc_tb", [ROOT / "fc_tb.sv", ip_path, TOP / "block_aer_linear_layer.v"]),
                ("legacy_lif", "GPT_conv_lif_sparse_multicore_tb", [TOP.parent / "tb/GPT/GPT_conv_lif_sparse_multicore_tb.v"] +
                 [(TOP / n if (TOP / n).exists() else TOP / "MNIST_old" / n) for n in ["conv_lif_layer_sparse.v", "conv_lif_sparse_core.v", "conv_lif_sparse_multicore.v",
                  "aer_event_fifo.v", "aer_event_arbiter.v", "bitmap_to_addr_stream.v",
                  "simple_dual_port_ram.v", "current_bank_2way_arbiter.v"]]),
                ("legacy_fc", "GPT_block_aer_linear_layer_tb", [TOP.parent / "tb/GPT/GPT_block_aer_linear_layer_tb.v",
                 TOP / "block_aer_linear_layer.v"]),
            ]
            for name, module, rtl in jobs:
                if "--modelsim" in sys.argv:
                    run([ms / "vlog.exe", "-sv", "+incdir+" + str(work)] + rtl, work, name + "_compile")
                    run([ms / "vsim.exe", "-c", "-onfinish", "stop", module,
                         "-do", "run -all; quit -f"], work, name + "_simulation")
                else:
                    run([IV / "iverilog.exe", "-g2012", "-s", module, "-I", work,
                         "-o", work / "unit.out"] + rtl, work, name + "_compile")
                    run([IV / "vvp.exe", work / "unit.out"], work, name + "_simulation")
        # 导出第一个真实验证样本，供64x320的photo_input IP初始化。
        on = (work / "on.mem").read_text().splitlines()[60:70]
        off = (work / "off.mem").read_text().splitlines()[60:70]
        words = [bits[i:i+16] for a,b in zip(on,off) for bits in [a,b] for i in range(0,256,16)]
        (TOP / "photo_input.coe").write_text("memory_initialization_radix=16;\nmemory_initialization_vector=\n" +
            ",\n".join(words) + ";\n", encoding="ascii")


if __name__ == "__main__":
    main()
