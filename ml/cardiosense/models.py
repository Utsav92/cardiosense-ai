"""Model A (multimodal waveform) and the neural baseline for Model B (daily HealthKit summaries)."""
import torch
from torch import nn
import torch.nn.functional as F


class ResidualBlock(nn.Module):
    def __init__(self, inp, out, stride=1, k=7):
        super().__init__()
        self.a = nn.Conv1d(inp, out, k, stride, k // 2, bias=False)
        self.n1 = nn.BatchNorm1d(out)
        self.b = nn.Conv1d(out, out, k, 1, k // 2, bias=False)
        self.n2 = nn.BatchNorm1d(out)
        self.skip = nn.Identity() if stride == 1 and inp == out else nn.Sequential(
            nn.Conv1d(inp, out, 1, stride, bias=False), nn.BatchNorm1d(out))

    def forward(self, x):
        y = F.gelu(self.n1(self.a(x)))
        return F.gelu(self.n2(self.b(y)) + self.skip(x))


class PPGEncoder(nn.Module):
    """1-D residual CNN. 750 samples -> 24 tokens."""

    def __init__(self, d=128):
        super().__init__()
        self.stem = nn.Sequential(nn.Conv1d(1, 48, 15, 2, 7, bias=False), nn.BatchNorm1d(48), nn.GELU())
        stages, inp = [], 48
        for out in (64, 96, 160, 224):
            stages += [ResidualBlock(inp, out, 2), ResidualBlock(out, out)]
            inp = out
        self.stages = nn.Sequential(*stages)
        self.project = nn.Conv1d(inp, d, 1)

    def forward(self, x):
        return self.project(self.stages(self.stem(x))).transpose(1, 2)


class MotionEncoder(nn.Module):
    """Temporal CNN with growing dilation over the three accelerometer axes."""

    def __init__(self, d=128):
        super().__init__()
        layers, inp = [], 3
        for out, dilation in ((32, 1), (48, 1), (64, 2), (96, 2), (128, 4)):
            layers += [nn.Conv1d(inp, out, 5, 2, 2 * dilation, dilation=dilation, bias=False), nn.BatchNorm1d(out), nn.GELU()]
            inp = out
        self.net = nn.Sequential(*layers)
        self.project = nn.Conv1d(inp, d, 1)

    def forward(self, x):
        return self.project(self.net(x)).transpose(1, 2)


class CrossAttention(nn.Module):
    """Written with plain matmuls so it converts cleanly to Core ML."""

    def __init__(self, d=128, heads=4):
        super().__init__()
        self.heads, self.size = heads, d // heads
        self.q, self.k, self.v, self.o = (nn.Linear(d, d) for _ in range(4))
        self.n1, self.n2, self.nk = nn.LayerNorm(d), nn.LayerNorm(d), nn.LayerNorm(d)
        self.ff = nn.Sequential(nn.Linear(d, 2 * d), nn.GELU(), nn.Dropout(0.1), nn.Linear(2 * d, d))

    def split(self, x):
        return x.reshape(x.shape[0], -1, self.heads, self.size).transpose(1, 2)

    def forward(self, query, context):
        c = self.nk(context)
        q, k, v = self.split(self.q(self.n1(query))), self.split(self.k(c)), self.split(self.v(c))
        w = torch.softmax(q @ k.transpose(-1, -2) / self.size ** 0.5, dim=-1)
        out = (w @ v).transpose(1, 2).reshape(query.shape[0], -1, self.heads * self.size)
        x = query + self.o(out)
        return x + self.ff(self.n2(x))


class WaveformModel(nn.Module):
    """mask = [ppg, accelerometer, height] availability. Absent modalities use learned placeholder tokens."""

    def __init__(self, d=128):
        super().__init__()
        self.ppg = PPGEncoder(d)
        self.motion = MotionEncoder(d)
        self.participant = nn.Sequential(nn.Linear(2, 64), nn.GELU(), nn.Linear(64, d))
        self.no_motion = nn.Parameter(torch.randn(1, 1, d) * 0.02)
        self.no_ppg = nn.Parameter(torch.randn(1, 1, d) * 0.02)
        self.position = nn.Parameter(torch.randn(1, 64, d) * 0.02)
        self.fusion = nn.ModuleList([CrossAttention(d), CrossAttention(d)])
        self.pool = nn.Sequential(nn.Linear(d, 64), nn.Tanh(), nn.Linear(64, 1))
        self.norm = nn.LayerNorm(d)
        self.head = nn.Sequential(nn.Dropout(0.2), nn.Linear(d, 1))

    def forward(self, ppg, accel, height, mask):
        has_ppg, has_acc, has_h = mask[:, 0:1, None], mask[:, 1:2, None], mask[:, 2:3]
        p = self.ppg(ppg)
        p = has_ppg * p + (1 - has_ppg) * self.no_ppg
        p = p + self.position[:, :p.shape[1]]
        m = self.motion(accel)
        m = has_acc * m + (1 - has_acc) * self.no_motion
        who = self.participant(torch.cat([height * has_h, has_h], dim=1)).unsqueeze(1)
        context = torch.cat([m, who], dim=1)
        x = p
        for block in self.fusion:
            x = block(x, context)
        w = torch.softmax(self.pool(x), dim=1)
        embedding = self.norm((w * x).sum(dim=1))
        return self.head(embedding), embedding


class DailyGRU(nn.Module):
    """Lightweight sequence model over 14 days x (5 values + 5 presence flags)."""

    def __init__(self, hidden=32):
        super().__init__()
        self.gru = nn.GRU(10, hidden, batch_first=True)
        self.head = nn.Sequential(nn.Dropout(0.2), nn.Linear(hidden, 1))

    def forward(self, daily):
        out, _ = self.gru(daily)
        embedding = out.mean(dim=1)
        return self.head(embedding), embedding


def info_nce(a, b, temperature=0.1):
    """Symmetric InfoNCE: row i of `a` and `b` come from the same instant; all other rows are negatives."""
    a, b = F.normalize(a, dim=1), F.normalize(b, dim=1)
    logits = a @ b.T / temperature
    target = torch.arange(len(a), device=a.device)
    return (F.cross_entropy(logits, target) + F.cross_entropy(logits.T, target)) / 2


def parameter_count(model):
    return sum(p.numel() for p in model.parameters())
