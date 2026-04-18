# AE_Core 增益控制升级设计文档

## 1. 设计概述

基于A2020 CMOS传感器数据手册,在原有AE_Core的基础上增加了增益(Gain)控制功能,实现更智能的自动曝光算法。

### 1.1 关键改进点

1. **增加增益控制**: 支持0x3110增益寄存器的配置
2. **快门优先策略**: 优先使用曝光时间调节,减少增益带来的噪声
3. **智能调节算法**: 根据画面亮暗情况选择不同的调节策略
4. **接口兼容性**: 最小化修改原AE_Core接口,降低集成难度

---

## 2. 传感器参数理解(重要!)

### 2.1 曝光寄存器特性

根据PDF文档第15-16页:

```verilog
// 曝光寄存器: 0x3048(低8位) + 0x3049(高8位)
// 地址: SHUTTER0[19:0]
// 默认值: 20'h8 (即8)
```

**关键特性:**
- ⚠️ **数值越小,画面越亮!** (寄存器值=8时最亮)
- ⚠️ **数值越大,画面越暗!** (寄存器值=1984时最暗)
- 必须设置为**偶数**
- 范围: 8 ~ (FRAME_LENGTH-4)
  - 对于FRAME_LENGTH=1988: 范围是 8~1984
- 最小值: 8 (曝光时间最短,画面最亮)
- 最大值: FRAME_LENGTH-4 = 1984 (曝光时间最长,画面最暗)

### 2.2 增益寄存器特性

根据PDF文档第18页:

```verilog
// 增益寄存器: 0x3110 
// 地址: GAIN_0[7:0]
// 默认值: 8'h00 (0dB)
```

**关键特性:**
- 增益范围: 0.0dB ~ 54.0dB
- 步进: 0.3dB/step
- 寄存器值计算: `增益(dB) = GAIN_0 × 0.3`

**增益分类:**
- 0x00 ~ 0x50 (0-24dB): **模拟增益** (低噪声,推荐使用)
- 0x50 ~ 0xB4 (24-54dB): **模拟+数字增益** (高噪声,尽量避免)

**我们的策略:**
- 最小增益: 0x00 (0dB, 画面最暗,噪声最低)
- 最大增益: 0x50 (24dB, 限制在纯模拟增益范围内)

---

## 3. 快门优先自动曝光算法

### 3.1 算法原理

**核心思想**: 
- 曝光时间调节**不引入噪声**
- 增益调节会**引入大量噪声**
- 因此优先使用曝光时间,只在必要时使用增益

### 3.2 调节策略

#### 策略A: 画面过亮 (avg_brightness > TARGET_BRIGHTNESS)

需要**降低**总曝光量,策略如下:

```
步骤1: 增大曝光寄存器值 (让曝光时间变长,画面变暗)
       ↓
       如果曝光已达最大值(1984)
       ↓
步骤2: 降低增益寄存器值 (进一步让画面变暗)
```

**代码实现:**
```verilog
if(avg_brightness > TARGET_BRIGHTNESS) begin
    // 先尝试增大曝光时间
    if(current_exposure < EXPOSURE_MAX) begin
        new_exposure <= current_exposure + delta;  // 增大曝光值
        update_exposure <= 1'b1;
    end
    // 曝光已到最大,降低增益
    else if(current_gain > GAIN_MIN) begin
        new_gain <= current_gain - 8'h08;  // 减少2.4dB
        update_gain <= 1'b1;
    end
end
```

#### 策略B: 画面过暗 (avg_brightness < TARGET_BRIGHTNESS)

需要**增加**总曝光量,策略如下:

```
步骤1: 降低增益寄存器值 (优先去除噪声)
       ↓
       如果增益已达最小值(0x00)
       ↓
步骤2: 减小曝光寄存器值 (让曝光时间变短,画面变亮)
       ↓
       如果曝光已达最小值(8)
       ↓
步骤3: 增大增益寄存器值 (不得已时提高增益)
```

**代码实现:**
```verilog
else begin  // 画面过暗
    // 先尝试降低增益
    if(current_gain > GAIN_MIN) begin
        new_gain <= current_gain - 8'h08;  // 减少2.4dB
        update_gain <= 1'b1;
    end
    // 增益已最小,减小曝光时间
    else if(current_exposure > EXPOSURE_MIN) begin
        new_exposure <= current_exposure - delta;  // 减小曝光值
        update_exposure <= 1'b1;
    end
    // 曝光已到最小,增大增益
    else if(current_gain < GAIN_MAX) begin
        new_gain <= current_gain + 8'h08;  // 增加2.4dB
        update_gain <= 1'b1;
    end
end
```

---

## 4. 接口说明

### 4.1 模块参数

```verilog
module AE_Core #(
    // 原有参数(保持不变)
    parameter integer W = 8,
    parameter VSYNC_ACTIVE_HIGH = 1'b1,
    parameter [15:0] TARGET_BRIGHTNESS = 128,
    parameter [15:0] EXPOSURE_MIN = 8,          // 最小曝光(画面最亮)
    parameter [15:0] EXPOSURE_MAX = 1984,       // 最大曝光(画面最暗)
    parameter [15:0] EXPOSURE_DEFAULT = 1000,
    
    // 新增参数
    parameter [7:0]  GAIN_MIN = 8'h00,          // 最小增益(0dB)
    parameter [7:0]  GAIN_MAX = 8'h50,          // 最大增益(24dB,纯模拟)
    parameter [7:0]  GAIN_DEFAULT = 8'h00,      // 默认增益(0dB)
    
    // 调节参数(保持不变)
    parameter integer ADJUST_THRESHOLD = 10,
    parameter integer UPDATE_INTERVAL = 2
)
```

### 4.2 输入/输出信号

**完全兼容原AE_Core接口!**

唯一变化是调试输出增加了增益信息:

```verilog
// 调试输出
output wire [15:0] dbg_current_exposure,  // 当前曝光值
output wire [7:0]  dbg_current_gain,      // 新增: 当前增益值
output wire [15:0] dbg_brightness,        // 当前亮度
output wire        dbg_update             // 更新标志
```

### 4.3 I2C配置接口

**完全保持不变:**

```verilog
output reg         config_clk,            // 配置时钟
output reg  [23:0] config_data,           // [23:16]=高地址,[15:8]=低地址,[7:0]=数据
output reg         config_data_valid      // 数据有效标志
```

---

## 5. 集成方法

### 5.1 替换原AE_Core

由于接口完全兼容,可以**直接替换**:

```verilog
// 原来的实例化
AE_Core #(
    .W(8),
    .TARGET_BRIGHTNESS(12),
    .EXPOSURE_MIN(8),
    .EXPOSURE_MAX(1200),
    .EXPOSURE_DEFAULT(8)
) u_ae_core (
    // ... 连接保持不变
);

// 替换为新版本 - 只需修改模块名和添加增益参数
AE_Core #(  // 模块名保持不变!
    .W(8),
    .TARGET_BRIGHTNESS(12),
    .EXPOSURE_MIN(8),
    .EXPOSURE_MAX(1200),
    .EXPOSURE_DEFAULT(8),
    // 新增增益参数(可选,有默认值)
    .GAIN_MIN(8'h00),
    .GAIN_MAX(8'h50),
    .GAIN_DEFAULT(8'h00)
) u_ae_core (
    // 所有连接完全不变!
    // 如果需要,可以连接新的调试信号
    .dbg_current_gain(debug_gain)  // 可选
);
```

### 5.2 参数配置建议

根据不同应用场景:

**场景1: 低噪声优先 (医疗内窥镜等)**
```verilog
.GAIN_MAX(8'h30)    // 限制在14.4dB以内
```

**场景2: 高灵敏度优先 (弱光环境)**
```verilog
.GAIN_MAX(8'h50)    // 允许使用全部模拟增益24dB
```

**场景3: 一般应用**
```verilog
.GAIN_MAX(8'h50)    // 默认配置
.EXPOSURE_MAX(1200) // 根据帧率调整
```

---

## 6. I2C写入时序

### 6.1 状态机扩展

原状态机有5个状态,新增2个状态支持增益:

```
IDLE (等待)
  ↓ (need_update && update_exposure)
WRITE_EXP_LOW (写0x3048)
  ↓
WAIT_EXP_LOW (等待100周期)
  ↓
WRITE_EXP_HIGH (写0x3049)
  ↓
WAIT_EXP_HIGH (等待100周期)
  ↓ (如果update_gain)
WRITE_GAIN (写0x3110) ← 新增
  ↓
WAIT_GAIN (等待100周期) ← 新增
  ↓
DONE (完成)
  ↓
IDLE
```

### 6.2 寄存器写入顺序

**情况1: 只更新曝光**
```
1. 写 0x3048 = exposure[7:0]
2. 写 0x3049 = exposure[15:8]
3. 完成
```

**情况2: 只更新增益**
```
1. 写 0x3110 = gain[7:0]
2. 完成
```

**情况3: 同时更新曝光和增益**
```
1. 写 0x3048 = exposure[7:0]
2. 写 0x3049 = exposure[15:8]
3. 写 0x3110 = gain[7:0]
4. 完成
```

---

## 7. 调试和验证

### 7.1 调试信号

```verilog
wire [15:0] debug_exposure;  // 当前曝光值
wire [7:0]  debug_gain;      // 当前增益值
wire [15:0] debug_brightness;// 当前亮度
wire        debug_update;    // 更新标志

AE_Core u_ae (
    // ...
    .dbg_current_exposure(debug_exposure),
    .dbg_current_gain(debug_gain),
    .dbg_brightness(debug_brightness),
    .dbg_update(debug_update)
);
```

### 7.2 预期行为

**初始状态:**
- exposure = EXPOSURE_DEFAULT (如1000)
- gain = GAIN_DEFAULT (如0x00)

**画面过亮 → 画面变暗:**
```
曝光: 1000 → 1200 → 1500 → 1800 → 1984(max)
增益: 0x00 → 0x00 → 0x00 → 0x00 → 0x00
                                    ↓ (曝光已最大)
                            增益开始降低
```

**画面过暗 → 画面变亮:**
```
增益: 0x10 → 0x08 → 0x00(min)
曝光: 1000 → 1000 → 1000
                      ↓ (增益已最小)
             曝光开始减小
曝光: 1000 → 800 → 500 → 200 → 8(min)
增益: 0x00 → 0x00 → 0x00 → 0x00 → 0x00
                                    ↓ (曝光已最小)
                            增益开始增大
```

---

## 8. 常见问题

### Q1: 为什么曝光数值越小画面越亮?

A: 这是A2020传感器的设计特性。SHUTTER0寄存器定义的是**曝光延迟时间**,值越小表示曝光启动越早,实际曝光时间越长,因此画面越亮。

### Q2: 为什么限制增益在24dB?

A: 根据PDF第18页,0~24dB是纯模拟增益范围,噪声较低。超过24dB会引入数字增益,噪声显著增加。可根据应用需求调整GAIN_MAX参数。

### Q3: 如何调整算法的响应速度?

A: 修改以下参数:
- `UPDATE_INTERVAL`: 更新频率(每N帧)
- `ADJUST_THRESHOLD`: 调整阈值(亮度差异)
- 调整步长: 代码中的`8'h08`(2.4dB)和`delta`值

### Q4: 画面闪烁怎么办?

A: 可能是调整步长太大。建议:
1. 增大`UPDATE_INTERVAL`(如改为3-5帧)
2. 减小调整步长
3. 增大`ADJUST_THRESHOLD`

---

## 9. 文件清单

```
AE_Core_with_Gain.v       - 带增益控制的AE核心模块
AE_Core_Design_Doc.md     - 本设计文档
```

## 10. 版本历史

- **v2.0 (2025-01-01)**: 
  - 增加增益控制功能
  - 实现快门优先策略
  - 完全兼容原AE_Core接口

- **v1.0**: 
  - 原始AE_Core模块(仅曝光控制)

---

## 附录: 参数对照表

| 参数名 | 典型值 | 范围 | 说明 |
|--------|--------|------|------|
| TARGET_BRIGHTNESS | 128 | 0-255 | 8bit时50%灰度 |
| EXPOSURE_MIN | 8 | 8-1984(偶数) | 最小曝光(最亮) |
| EXPOSURE_MAX | 1984 | 8-1984(偶数) | 最大曝光(最暗) |
| GAIN_MIN | 0x00 | 0x00-0xB4 | 最小增益(0dB) |
| GAIN_MAX | 0x50 | 0x00-0xB4 | 最大增益(24dB) |
| ADJUST_THRESHOLD | 10 | 1-255 | 调整触发阈值 |
| UPDATE_INTERVAL | 2 | 1-7 | 更新间隔(帧) |

---

**设计者**: Claude
**日期**: 2025-01-01
**基于文档**: A2020_datasheet_Ch_v1_34.pdf
