# generate_rom_ads1115.py
# 用于生成 ADS1115 + PT100 温度非线性校准的 Vivado COE 文件
#
# 与 ADC128S102 版本的区别：
#   - ADC 位数：16-bit（单端正电压，Data 范围 0 ~ 32767）
#   - 参考电压：±6.144V（FSR_GAIN0），正半量程 0 ~ +6.144V
#   - 电压公式：Vout = Data / 32768 * 6.144
#   - ROM 深度：32768 项
#
# 温度公式推导（复现 PT100.md 的推导过程，仅替换电压公式）：
#   Vout = 50 * (R / (2000 + R) - 1/21)
#   R = 100 + 0.385 * T
#   联立消去 R，解出 T 关于 Vout 的表达式：
#     T = (2000*(21*Vout+50)/(1000-21*Vout) - 100) / 0.385
#   其中 Vout = Data * 6.144 / 32768

filename = "pt100_exact_temp_ads1115.coe"

with open(filename, "w") as f:
    f.write("memory_initialization_radix=10;\n")
    f.write("memory_initialization_vector=\n")

    for data in range(32768):
        # Step 1: ADC 码值 → 电压
        Vout = data * 6.144 / 32768.0

        # Step 2: 电压 → 电阻（电桥反解）
        # 推导结果：R = 2000 * (21*Vout + 50) / (1000 - 21*Vout)
        numerator = 2000.0 * (21.0 * Vout + 50.0)
        denominator = 1000.0 - 21.0 * Vout

        if denominator <= 0:
            # Vout >= 1000/21 ≈ 47.62V，远超 ADC 量程，不会发生
            R = 0.0
        else:
            R = numerator / denominator

        # Step 3: 电阻 → 温度
        # R = 100 + 0.385 * T  →  T = (R - 100) / 0.385
        T = (R - 100.0) / 0.385

        # 当 Vout 为负 (Data 对应电压为负) 时 T < 0，
        # 但 PT100 电桥在 0°C 时平衡，正电压对应正温度，此处正常处理即可

        # 放大 10000 倍，四舍五入为整数
        T_scaled = int(round(T * 10000))

        if data == 32767:
            f.write(f"{T_scaled};\n")
        else:
            f.write(f"{T_scaled},\n")

print(f"成功生成 {filename}，共 32768 个数据点，精度放大 10000 倍。")
print(f"")
print(f"ADS1115 参数：")
print(f"  - ADC 位数：16-bit（0 ~ 32767）")
print(f"  - 量程：FSR = ±6.144V（正半量程 0 ~ +6.144V）")
print(f"  - Vout = Data / 32768 * 6.144")
print(f"")
print(f"验证（Data = 1061，期望室温附近）：")
Vout_test = 1061 * 6.144 / 32768.0
R_test = 2000.0 * (21.0 * Vout_test + 50.0) / (1000.0 - 21.0 * Vout_test)
T_test = (R_test - 100.0) / 0.385
print(f"  Data = 1061 → Vout = {Vout_test:.4f}V → R = {R_test:.2f}Ω → T = {T_test:.2f}°C")
