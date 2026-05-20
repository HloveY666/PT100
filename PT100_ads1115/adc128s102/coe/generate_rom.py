# generate_rom.py
# 用于生成 PT100 温度非线性校准的 Vivado COE 文件

filename = "pt100_exact_temp.coe"

with open(filename, "w") as f:
    # 写入 COE 文件的文件头，声明数据是 10 进制
    f.write("memory_initialization_radix=10;\n")
    f.write("memory_initialization_vector=\n")
    
    # 遍历 ADC 的 4096 个可能值
    for data in range(4096):
        # 使用你推导的绝对精确公式
        denominator = 40960000.0 - 693.0 * data
        
        # 防止除零（虽然在这个量程内不会发生，严谨起见）
        if denominator == 0:
            T = 0
        else:
            T = (3780000.0 * data) / denominator
            
        # 放大 10000 倍，保留 4 位小数精度，并四舍五入为整数
        T_scaled = int(round(T * 10000))
        
        # 最后一个数字用分号结尾，前面的用逗号结尾
        if data == 4095:
            f.write(f"{T_scaled};\n")
        else:
            f.write(f"{T_scaled},\n")

print(f"成功生成 {filename}，共 4096 个数据点，精度放大 10000 倍。")