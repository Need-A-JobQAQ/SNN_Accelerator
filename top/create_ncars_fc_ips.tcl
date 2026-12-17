# 在打开目标Vivado工程后source此脚本；不修改旧weights_0～9。
if {[current_project -quiet] eq ""} { error "Open the target Vivado project first." }
set weight_dir [file dirname [file normalize [info script]]]
foreach channel {0 1} {
    set name ncars_fc_weights_$channel
    set coe [file join $weight_dir ncars_fc_ch${channel}.coe]
    if {![file exists $coe]} { error "Missing COE: $coe" }
    if {[llength [get_ips -quiet $name]] == 0} {
        create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 -module_name $name
    }
    set_property -dict [list \
        CONFIG.Memory_Type {Single_Port_ROM} \
        CONFIG.Write_Width_A {64} \
        CONFIG.Read_Width_A {64} \
        CONFIG.Write_Depth_A {256} \
        CONFIG.Enable_A {Use_ENA_Pin} \
        CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
        CONFIG.Register_PortA_Output_of_Memory_Core {false} \
        CONFIG.Use_REGCEA_Pin {false} \
        CONFIG.Use_RSTA_Pin {false} \
        CONFIG.Load_Init_File {true} \
        CONFIG.Coe_File $coe] [get_ips $name]
    generate_target all [get_ips $name]
}
update_compile_order -fileset sources_1
puts "N-CARS FC IPs generated: 64x256, ENA, registered primitive output, latency=2."
