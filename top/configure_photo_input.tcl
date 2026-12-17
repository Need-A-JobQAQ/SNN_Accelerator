# 在目标Vivado工程中执行；复用photo_input名称，不新建输入存储接口。
if {[current_project -quiet] eq ""} { error "Open the target Vivado project first." }
set input_dir [file dirname [file normalize [info script]]]
set coe [file join $input_dir photo_input.coe]
if {![file exists $coe]} { error "Missing COE: $coe" }
if {[llength [get_ips -quiet photo_input]] != 1} {
    error "Expected exactly one existing photo_input IP in the target project."
}
set_property -dict [list \
    CONFIG.Memory_Type {Single_Port_ROM} \
    CONFIG.Write_Width_A {64} \
    CONFIG.Read_Width_A {64} \
    CONFIG.Write_Depth_A {320} \
    CONFIG.Enable_A {Use_ENA_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortA_Output_of_Memory_Core {false} \
    CONFIG.Use_REGCEA_Pin {false} \
    CONFIG.Use_RSTA_Pin {false} \
    CONFIG.Load_Init_File {true} \
    CONFIG.Coe_File $coe] [get_ips photo_input]
generate_target all [get_ips photo_input]
update_compile_order -fileset sources_1
puts "photo_input configured: 64x320, address width 9, read latency 2."
