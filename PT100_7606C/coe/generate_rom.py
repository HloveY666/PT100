# generate_rom.py
# 用于生成 PT100 温度非线性校准的 Vivado COE 文件
# AD7606 版本 (16-bit ADC, ±5V 范围)
#
# 公式: T = 6300000 * Data / (360448000 - 1155 * Data)
# 输出: T * 10000 (定点整数)
#
# ROM 深度: 65536 (2^16)
# 数据宽度: 32-bit
# 内存占用: 65536 * 32 / 8 = 262144 字节 = 256 KB

filename = "pt100_exact_temp_16bit.coe"
MAX_ADDR = 65536  # 2^16

with open(filename, "w") as f:
    # 写入 COE 文件的文件头，声明数据是 10 进制
    f.write("memory_initialization_radix=10;\n")
    f.write("memory_initialization_vector=\n")

    for data in range(MAX_ADDR):
        # AD7606 ±5V 范围:
        #   - 负码值 (32768~65535 对应 -32768~-1) 在 PT100 应用中不会出现
        #     因为电桥输出始终 >= 0V；为鲁棒性，对负码值输出 0
        #   - 当 data > 32767 时 (16-bit unsigned 表示中的补码负值),
        #     denominator 仍按公式计算，可能产生无意义值，钳位为 0
        if data > 32767:
            T_scaled = 0
        else:
            denominator = 360448000.0 - 1155.0 * data

            if denominator <= 0:
                T_scaled = 0x7FFFFFFF  # 饱和到最大值 (表示超量程)
            else:
                T = (6300000.0 * data) / denominator

                # 放大 10000 倍，保留 4 位小数精度，并四舍五入为整数
                T_scaled = int(round(T * 10000))

        # 最后一个数字用分号结尾，前面的用逗号结尾
        if data == MAX_ADDR - 1:
            f.write(f"{T_scaled};\n")
        else:
            f.write(f"{T_scaled},\n")

print(f"成功生成 {filename}")
print(f"共 {MAX_ADDR} 个数据点，精度放大 10000 倍")
print(f"内存占用: {MAX_ADDR * 32 / 8 / 1024:.0f} KB")
print(f"有效数据范围: 0 ~ 32767 (对应 0V ~ +5V)")
print(f"公式: T = 6300000 * Data / (360448000 - 1155 * Data)")
