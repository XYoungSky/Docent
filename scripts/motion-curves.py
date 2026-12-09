#!/usr/bin/env python3
"""把 Swift 里 `Motion` 用到的弹簧动画换算成网页的缓动曲线，结果抄进 Resources/Web/motion.css。

SwiftUI 的 Spring(duration: d, bounce: b)：ω0 = 2π / d，阻尼比 ζ = 1 − b；.spring(response: r, dampingFraction: f)：ω0 = 2π / r，ζ = f。
从 0 走到 1 的位置按弹簧公式采样，取到和 1 的误差一直在 0.1% 以内为止，这段时间就是网页里的时长。
输出：linear() 曲线（WebKit 17.2 起支持，macOS 14.2+）和拟合的 cubic-bezier（更早的系统退回用它）。

用法：python3 scripts/motion-curves.py
"""
import itertools
import math

SPRINGS = {
    # 名字: (ω0, ζ)，和 Views/Theme.swift 的 Motion 对应
    "snappy  .snappy(duration: 0.22)": (2 * math.pi / 0.22, 0.85),
    "smooth  .smooth(duration: d)（形状和 d 无关，时长按 d 缩放）": (2 * math.pi / 0.34, 1.0),
    "pop     .spring(response: 0.34, dampingFraction: 0.78)": (2 * math.pi / 0.34, 0.78),
}
SMOOTH_DURATIONS = {"page 0.34": 0.34, "rowIn 0.3": 0.30, "rowOut 0.2": 0.20}


def spring(omega, zeta, eps=0.001):
    def x(t):
        if zeta < 1:
            wd = omega * math.sqrt(1 - zeta * zeta)
            return 1 - math.exp(-zeta * omega * t) * (math.cos(wd * t) + zeta * omega / wd * math.sin(wd * t))
        return 1 - math.exp(-omega * t) * (1 + omega * t)

    t, dt, settle = 0.0, 0.0005, 0.0
    while t < 3:
        if abs(x(t) - 1) > eps:
            settle = t
        t += dt
    return x, settle + dt


def bezier_y(x1, y1, x2, y2, s):
    lo, hi = 0.0, 1.0
    for _ in range(40):
        m = (lo + hi) / 2
        if 3 * x1 * m * (1 - m) ** 2 + 3 * x2 * m * m * (1 - m) + m ** 3 < s:
            lo = m
        else:
            hi = m
    m = (lo + hi) / 2
    return 3 * y1 * m * (1 - m) ** 2 + 3 * y2 * m * m * (1 - m) + m ** 3


def fit(f):
    grid = [i / 20 for i in range(21)]
    best = None
    for x1, y1, x2 in itertools.product(grid, grid, grid):
        err = sum((bezier_y(x1, y1, x2, 1, s / 30) - min(f(s / 30), 1.0)) ** 2 for s in range(31))
        if best is None or err < best[0]:
            best = (err, x1, y1, x2, 1)
    return best[1:]


def number(p):
    return str(int(p)) if p in (0, 1) else f"{p:.4f}".rstrip("0").rstrip(".")


for name, (omega, zeta) in SPRINGS.items():
    x, settle = spring(omega, zeta)
    points = [x(settle * i / 28) for i in range(29)]
    points[0], points[-1] = 0, 1
    print(name)
    print(f"  时长 {settle * 1000:.0f}ms")
    print("  linear(" + ", ".join(number(p) for p in points) + ")")
    print("  cubic-bezier(%g, %g, %g, %g)" % fit(lambda s: x(settle * s)))
    if zeta == 1:
        for label, d in SMOOTH_DURATIONS.items():
            print(f"  {label}: {spring(2 * math.pi / d, 1.0)[1] * 1000:.0f}ms")
