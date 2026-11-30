# t-digest

[![CI](https://github.com/MnO2/t-digest/actions/workflows/CI.yml/badge.svg)](https://github.com/MnO2/t-digest/actions/workflows/CI.yml)
[![codecov](https://codecov.io/gh/MnO2/t-digest/branch/master/graph/badge.svg)](https://codecov.io/gh/MnO2/t-digest)
[![crates.io](https://img.shields.io/crates/v/tdigest.svg)](https://crates.io/crates/tdigest)
[![docs.rs](https://docs.rs/tdigest/badge.svg)](https://docs.rs/tdigest)
[![License: Apache-2.0](https://img.shields.io/crates/l/tdigest.svg)](LICENSE)

[English](README.md) | **繁體中文**

[t-digest](https://arxiv.org/abs/1902.04023) 資料結構的 Rust 實作，用一種一維 k-means 分群的變體，線上累積分位數（quantile）、截尾平均數（trimmed mean）這類以排名為基礎的統計量。

實作方式依循 Facebook 的 [folly TDigest](https://github.com/facebook/folly/blob/master/folly/stats/TDigest.cpp)。

## 特色

- **近似分位數**，在尾端（p99、p99.9）的解析度更細
- **可合併**：不同機器或執行緒上算出的 digest 可以合併
- **精簡**：保留的狀態大小取決於壓縮參數，與樣本數無關
- **演算法經過驗證**：Lean 4 模型證明了記憶體有上界、摘要統計量精確、分位數與排名估計單調，Rust 程式碼再逐位元對照該模型測試（[詳見](#驗證)）
- 預設**零相依**（`serde` 支援放在 feature flag 後面）
- **支援 `no_std` + `alloc`**，serde 在沒有 `std` 時也能用

## 安裝

在 `Cargo.toml` 加入：

```toml
[dependencies]
tdigest = "1.1"
```

### 選用 feature

| Feature | 說明 |
|-------------|------------------------------------------------|
| `std` | 預設開啟；`no_std` 建置時關掉 |
| `serde` | 為 `TDigest` 與 `Centroid` 提供 `Serialize`/`Deserialize` |
| `use_serde` | `serde` 的舊名稱，已棄用，保留作相容 |

```toml
[dependencies]
tdigest = { version = "1.1", features = ["serde"] }
```

## 快速開始

```rust
use tdigest::TDigest;

// 建立壓縮參數為 100 的 digest
let t = TDigest::new_with_size(100);

// 餵進一百萬個值
let values: Vec<f64> = (1..=1_000_000).map(f64::from).collect();
let t = t.merge_sorted(values);

// 估計分位數
let p99 = t.estimate_quantile(0.99).unwrap();
let expected = 990_000.0;
assert!((expected - p99).abs() / expected < 0.01);
```

## 用法

### 建立 digest

```rust
use tdigest::TDigest;

// 指定壓縮參數（在準確度與記憶體之間取捨）
let t = TDigest::new_with_size(100);

// 預設值（max_size = 100）
let t = TDigest::default();
```

### 加入資料

```rust
use tdigest::TDigest;

let t = TDigest::new_with_size(100);

// 已排序的資料（最快）
let sorted = vec![1.0, 2.0, 3.0, 4.0, 5.0];
let t = t.merge_sorted(sorted);

// 未排序的資料（內部會排序）
let unsorted = vec![5.0, 3.0, 1.0, 4.0, 2.0];
let t = t.merge_unsorted(unsorted);
```

`merge_sorted` 要求輸入遞增。不確定順序時請用 `merge_unsorted`。兩者都借用原本的
digest、回傳一個新的 digest；要保留插入的資料，就得留住回傳值。

串流輸入請用有緩衝的可變 API，並在以 centroid 為基礎的查詢前先 flush：

```rust
use tdigest::TDigest;

let mut t = TDigest::new_with_size(100);
for value in [5.0, 3.0, 1.0, 4.0, 2.0] {
    t.push(value);
}
t.flush();
assert_eq!(t.estimate_quantile(0.5), Some(3.0));
```

`push`、`extend_values` 與標準的 `Extend<f64>` 會立即更新 `count`、`sum`、`mean`、
`min`、`max` 與 `is_empty`。在 `estimate_quantile`、`quantiles`、`estimate_rank`、
`trimmed_mean`、`centroids`、不可變合併或序列化之前，請先呼叫 `flush`。緩衝區滿了會自動
壓縮，所以只裝了一部分的緩衝區仍需明確 flush。

從 iterator collect 會建立預設壓縮參數的 digest，並在回傳前 flush：

```rust
use tdigest::TDigest;

let t: TDigest = [5.0, 1.0, 3.0].into_iter().collect();
assert_eq!(t.estimate_quantile(0.5), Some(3.0));
```

### 查詢

```rust
use tdigest::TDigest;

let t = TDigest::new_with_size(100);
let t = t.merge_sorted(vec![1.0, 2.0, 3.0, 4.0, 5.0]);

// 空的 digest 回傳 None，否則回傳 Some(value)
let median = t.estimate_quantile(0.5);  // ~3.0
let min    = t.min();                    // Some(1.0)
let max    = t.max();                    // Some(5.0)
let mean   = t.mean();                   // Some(3.0)
let count  = t.count();                  // 5.0
let sum    = t.sum();                    // 15.0

// 一次估計多個分位數；保留輸入順序
let percentiles = t.quantiles(&[0.5, 0.9, 0.99]);

// 近似的 CDF，以及分佈中間 80% 的平均
let rank = t.estimate_rank(3.0);
let middle_mean = t.trimmed_mean(0.1, 0.9);
```

小於等於 0 的分位數回傳最小值，大於等於 1 的回傳最大值。`trimmed_mean` 會把邊界夾在
`[0, 1]` 之內，區間為空或邊界是 NaN 時回傳 `None`。空的 digest 在排名與截尾平均的查詢上
也回傳 `None`。這些查詢是在壓縮後的資料上內插，不一定等於精確的樣本分位數或經驗 CDF。

### 合併 digest（分散式／平行運算）

```rust
use tdigest::TDigest;

// 各自建立 digest（例如在不同執行緒上）
let data: Vec<f64> = (1..=10_000).map(f64::from).collect();
let mut digests = Vec::new();
for chunk in data.chunks(1000) {
    let t = TDigest::new_with_size(100);
    let t = t.merge_unsorted(chunk.to_vec());
    digests.push(t);
}

// 合併成一個 digest
let combined = TDigest::merge_digests(digests);
let p99 = combined.estimate_quantile(0.99);
```

以可變 API 建立的 digest，合併前請先 flush。結果採用輸入中最大的 `max_size`；輸入向量為空
時，產生預設大小 100 的空 digest。反覆合併可能改變估計值，請用應用程式實際的合併方式量測
準確度。

### 序列化（serde）

開啟 `serde` feature 後，可搭配任何 serde 相容的格式。已棄用的 `use_serde` 別名仍保留給
既有使用者。

```rust
use tdigest::TDigest;

let t = TDigest::new_with_size(100);
let t = t.merge_sorted(vec![1.0, 2.0, 3.0]);

let json = serde_json::to_string(&t).unwrap();
let restored: TDigest = serde_json::from_str(&json).unwrap();
```

要讓這個 JSON 範例的有限浮點數精確往返，請在相依套件加入
`serde_json = { version = "1.0", features = ["float_roundtrip"] }`。沒有這個 feature，
JSON 解析可能讓 centroid 的值產生微小的捨入差異。

尚待處理的輸入緩衝區不會被序列化。使用可變 API 後務必先 `flush`：沒有 flush 也能序列化
成功，但會遺失尚未處理的樣本，摘要統計量卻還算著它們。反序列化會驗證 centroid 的順序、
權重、極值與計數的一致性，拒絕不一致的資料，例如因遺漏緩衝區而計數對不上的情況。1.0 的
格式以 `Option<f64>` 表示 `min` 與 `max`；舊版本寫出的資料是否需要轉換，取決於序列化格式。

## 壓縮參數

正整數 `max_size` 控制準確度與記憶體之間的取捨；不接受 0。預設為 100。

| `max_size` | Centroid 資料量（約） | 滿載的輸入緩衝區 |
|------------|----------------------------|-----------------------|
| 50         | 0.8 KB                     | 2 KB                  |
| 100        | 1.6 KB                     | 4 KB                  |
| 200        | 3.2 KB                     | 8 KB                  |
| 500        | 8 KB                       | 20 KB                 |

每個 centroid 是兩個 `f64`（16 bytes）；串流緩衝區最多存 `5 * max_size` 個值（每個 8
bytes），在第一次可變插入時配置，flush 後重複使用。只用批次 API 的 digest 不會配置這個
緩衝區。上表是以十進位 KB 計算的資料量，不含 digest 結構本身、向量的多餘容量、配置器開銷、
輸入向量以及合併時的暫存空間。`max_size` 是壓縮目標，不是精確的位元組預算。

較大的值通常較準確，代價是更多記憶體與合併工作。先用預設的 100，再以自己的資料分佈量測。

## 輸入與數值限制

插入的值必須是有限的。NaN 與正負無限大違反輸入契約：debug 建置會拒絕，release 建置下的
估計結果則未定義。NaN 也違反 `estimate_quantile`、`quantiles` 與 `estimate_rank` 的契約；
`trimmed_mean` 則在邊界為 NaN 時回傳 `None`。

計數與總和都用 `f64`。整數計數只在 `2^53` 以內精確，有限值的總和也可能溢位成無限大或
NaN。`mean` 通常計算 `sum / count`；總和不是有限值時，退而以 centroid 與待處理值的加權
平均近似。這個退路的時間與保留的狀態大小成線性。`sum` 本身仍是非有限值：JSON 這類格式
無法往返這種值。需要有限的總和或以 JSON 儲存時，請先縮放輸入。

## 最低支援的 Rust 版本（MSRV）

Rust **1.62**，由 CI 驗證。

## `no_std`

關掉預設 feature，即可只用 `alloc`、不用 `std`：

```toml
[dependencies]
tdigest = { version = "1.1", default-features = false }
```

在這個設定下加上 `features = ["serde"]`，serde 一樣能用。

## 驗證

演算法以 [Lean 4](lean/) 建模，並證明：對任何遵守 API 契約的 `push`、`flush`、
`merge_sorted`、`merge_unsorted` 與 `merge_digests` 呼叫序列，

- **記憶體有上界：** centroid 最多 `max_size` 個，輸入緩衝區少於 `5 * max_size` 個值。
- **統計量精確：** `count`、`sum`、`min`、`max` 與 `mean` 正好是插入值的統計量，flush 前
  也一樣。
- **壓縮不失真：** centroid 的權重正好數著插入的值，加權平均正好是這些值的平均。
- **估計合理：** `estimate_quantile` 對 `q` 單調、不超出 `[min, max]`，`quantiles` 回傳相同
  的值；`estimate_rank` 單調、落在 `[0, 1]`；`trimmed_mean(0.0, 1.0)` 就是平均數。

這些定理在精確算術下成立。Rust 程式碼則是在隨機操作序列上，逐位元對照同一份 Lean 定義以
IEEE-754 算術執行的結果。[docs/verification.md](docs/verification.md) 寫明了精確的定理
敘述、哪些沒有證明，以及這些結果在浮點數下成立到什麼程度：分位數估計在 `f64` 下也是單調
不減的，這由計算方式本身保證，即使 `count` 與 centroid 權重的總和不一致也成立；回歸測試會在
每個 centroid 的邊界上檢查這一點。

```bash
./scripts/verify.sh   # Lean 證明、公理稽核、lint、所有測試（含差分測試）
```

## 效能與準確度

單執行緒、每種分佈一百萬個值、壓縮參數 100，在 Apple M4 Pro 上量測。排名誤差是 `q` 與
「小於估計值的資料比例」之間的距離，取七個分位數（p0.1 到 p99.9）與六種分佈中的最大值。

| Sketch | 輸入速度 | 查詢 | 大小 | 最大排名誤差 | 對數常態 p99.9 |
| --- | ---: | ---: | ---: | ---: | ---: |
| **tdigest**，逐一插入 | 76 M/s | 34 ns | 1.6 kB | 2.9e-3 | 4.9% |
| **tdigest**，一次排序好的批次 | 1045 M/s | 34 ns | 1.6 kB | 9.5e-5 | 0.77% |
| tdigest 1.0.1，一次排序好的批次 | 590 M/s | 18 ns | 1.6 kB | 2.0e-4 | 5.4% |
| tdigest 0.2.3，逐一插入 | 4.3 M/s | 13 ns | — | 1.8e-3 | 2.2% |
| datasketches 0.7.0 t-digest | 40 M/s | 46 ns | 2.5 kB | 1.1e-3 | 0.13% |
| pdatastructs 0.7.0 t-digest | 39 M/s | 28 ns | 1.2 kB | 6.9e-4 | 4.8% |
| sketches-ddsketch 0.4.2 | 179 M/s | 162 ns | 13 kB | 4.0e-1 | 0.10% |
| datasketches 0.7.0 KLL | 37 M/s | 2.8 µs | 4.9 kB | 9.1e-3 | 25% |

**tdigest** 這兩列是本儲存庫目前的版本，其分位數內插會重現每個 centroid 的平均值（見
[變更紀錄](CHANGELOG.md)）：在偏斜的資料上，尾端估計比 1.0.1 準確好幾倍，代價是查詢變慢；
逐一插入時，分佈中段的排名誤差可能變大。排序好的批次輸入也比 1.0.1 快了 1.8 倍，和 0.2.3
一樣快，計算結果不變。批次輸入比逐一插入更快也更準確。DDSketch 保證的是值的相對誤差而非排名誤差，在 adversarial 輸入中重複值形成的高原
上會放錯位置。完整的表格、更多 crate 與這些觀察的根據，見
[docs/benchmarks.md](docs/benchmarks.md)。

```bash
cargo bench                                   # 本 crate 的 Criterion 基準測試
cargo run --release --example accuracy        # 六種分佈上精確與估計分位數的比較
cd comparison && cargo run --release          # 與其他分位數 sketch 的比較
```

本 crate 不提供與分佈無關的誤差上界。尾端解析度會隨壓縮參數提高，但偏斜、重複值、分佈中
的空隙、批次邊界與合併順序都可能影響估計。

## 目錄結構

| 路徑 | 內容 |
| --- | --- |
| [`src/lib.rs`](src/lib.rs) | 函式庫本體，含單元測試與性質測試 |
| [`tests/`](tests) | 公開 API 的回歸測試，以及對照 Lean 模型的差分測試 |
| [`lean/`](lean) | Lean 4 模型、證明、公理稽核與 `tdigest-model` 執行檔 |
| [`benches/`](benches)、[`examples/`](examples) | Criterion 基準測試與準確度量測工具 |
| [`comparison/`](comparison) | 與其他 Rust 分位數 sketch 的比較（獨立套件） |
| [`fuzz/`](fuzz) | cargo-fuzz 目標（獨立套件，需 nightly） |
| [`docs/`](docs) | 架構、驗證、基準測試與改進計畫 |
| [`scripts/verify.sh`](scripts/verify.sh) | 一個指令跑完所有檢查 |

## 文件

- [docs.rs 上的 API 文件](https://docs.rs/tdigest)
- [架構與內部實作](docs/architecture.md)
- [驗證](docs/verification.md)
- [基準測試](docs/benchmarks.md)
- [文件索引](docs/README.md)

## 參與貢獻

見 [CONTRIBUTING.md](CONTRIBUTING.md)。簡單說：執行 `./scripts/verify.sh`；凡是會影響
計算結果的修改，`src/lib.rs` 與 `lean/TDigest/Model.lean` 要一起改。

## 授權

Apache-2.0，詳見 [LICENSE](LICENSE)。
