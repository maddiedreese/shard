# My Nemotron Ultra 253B experiment

I ran NVIDIA Llama 3.1 Nemotron Ultra 253B v1 using [Bartowski's 53.65 GB IQ1_S GGUF](https://huggingface.co/bartowski/nvidia_Llama-3_1-Nemotron-Ultra-253B-v1-GGUF), split across two files. The coordinator was a 14-inch M3 MacBook Pro with 16 GiB of unified memory. The Windows workers used CPU backends over wired Ethernet. The runtime was [Unsloth b12776-mix-ef2df21](https://github.com/unslothai/llama.cpp/releases/tag/b12776-mix-ef2df21), reported as `b12776-5a0c0deaa` on the Mac.

## Results

I asked “What is 2 + 2? Answer in one sentence.” It answered **“The result of 2 + 2 is 4.”** and exited with code 0.

| Measurement | Result |
| --- | ---: |
| Launch through completion | 11m 51s |
| Load and warmup | About 5m 43s |
| Prompt processing | 0.38 tokens/s |
| Generation | 0.042 tokens/s, about 24 seconds per token |
| Context and local KV cache | 256 tokens, 64 MiB |

| Machine | RAM reported | Offloaded layer assignments | Offloaded model weights |
| --- | ---: | ---: | ---: |
| M3 MacBook Pro | 16 GiB unified | 37 on Metal | 10.08 GiB |
| Windows worker 1 | 15.7 GiB | 38 | 10.95 GiB |
| Windows worker 2 | 5.9 GiB | 0 | 0 GiB |
| Windows worker 3 | 11.8 GiB | 9 | 3.81 GiB |
| Windows worker 4 | 15.6 GiB | 15 | 5.76 GiB |
| Windows worker 5 (Core i7-10750H) | 15.7 GiB | 13 | 6.17 GiB |

The Mac CPU handled the layers left by the fitter. Four Windows workers held **26.7 GiB (28.7 GB)** of model weights. Actual network bytes sent were unmeasured. I left worker 6 out after repeated RPC failures. In a separate Gemma 3 1B Q4_K_M check, the Mac alone generated **53.6 tokens/s** and the Mac with workers 1–5 generated **6.8 tokens/s**.

## Reproduce the run

Follow the [README](../README.md), then deploy and start Windows workers 1–5 on the example subnet. In a second Mac terminal, run the preset with the same prompt and memory settings. Allow enough free disk space for both GGUF files on the Mac.

```bash
bash shard.sh nemotron 1 2 3 4 5
```

After downloading the runtime and model, set `SHARD_OFFLINE=1` to use the local cache. Available memory can change the layer distribution on subsequent runs. For another topology, use `shard.py run` with your worker addresses and the same GGUF.
