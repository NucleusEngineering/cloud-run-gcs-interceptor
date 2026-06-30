# Monthly Cost Estimation (100 Million Requests/Month)

This document provides a detailed cost estimation for the Cloud Run Image Resizing Proxy and Cloud CDN architecture, based on a target of **100 Million requests per month**.

## Key Assumptions
* **Total Requests**: 100,000,000 per month.
* **Average Resized Image Size**: 50 KB (typical for 64x64, 128x128, 256x256, and 512x512 web-optimized JPEG/PNGs).
* **Average Original Image Size**: 1.5 MB (only downloaded on cache misses).
* **Total Egress Data (Internet)**: ~5,000 GB (5 TB) per month.
* **Average Resize Processing Time**: 300ms (0.3 seconds) per cache miss.
* **Cloud Run Configuration**: 1 vCPU, 512 MiB RAM.
* **Region**: `europe-west10` (pricing tier).

---

## Cost Comparison by Cache Hit Rate

Because Cloud Run and GCS are only billed when a request misses the CDN cache, the **Cache Hit Rate** is the primary driver of compute and GCS operation costs.

| Component | 95% Cache Hit Rate (Expected) | 99% Cache Hit Rate (Optimal) | 90% Cache Hit Rate (Pessimistic) |
| :--- | :--- | :--- | :--- |
| **Cloud CDN** | $475.00 | $475.00 | $475.00 |
| **Cloud Run** | $32.55 | $6.51 | $65.10 |
| **Cloud Storage** | $22.00 | $4.40 | $44.00 |
| **Total / Month** | **$529.55** | **$485.91** | **$584.10** |
| **Cost per 1M Requests** | **$5.30** | **$4.86** | **$5.84** |

---

## Detailed Breakdown (95% Cache Hit Rate Scenario)

### 1. Google Cloud CDN
* **Cache Lookups**:
  * Charged at $0.0075 per 10,000 lookups.
  * 100M lookups = 10,000 units.
  * **Cost**: `10,000 * $0.0075 = $75.00`
* **Cache Outbound Data Transfer (Egress)**:
  * Charged at $0.08 per GB (North America / Europe tier, first 10 TB).
  * 5,000 GB (5 TB) of egress.
  * **Cost**: `5,000 * $0.08 = $400.00`
* **Subtotal**: **$475.00**

### 2. Google Cloud Run (5% Cache Misses = 5M Requests)
On a cache miss, the request hits Cloud Run. Out of 5 million cache misses, we assume 4 million are valid resizes and 1 million are 404s.
* **Request Charge**:
  * Charged at $0.40 per million requests.
  * 5 million requests.
  * **Cost**: `5 * $0.40 = $2.00`
* **vCPU Allocation**:
  * 4M resizes * 0.3s = 1,200,000 vCPU-seconds.
  * 1M 404s * 0.01s = 10,000 vCPU-seconds.
  * Total: 1,210,000 vCPU-seconds.
  * Charged at $0.00002400 per vCPU-second.
  * **Cost**: `1,210,000 * $0.000024 = $29.04`
* **Memory Allocation**:
  * 1,210,000 seconds * 0.5 GiB = 605,000 GiB-seconds.
  * Charged at $0.00000250 per GiB-second.
  * **Cost**: `605,000 * $0.00000250 = $1.51`
* **Subtotal**: **$32.55**

### 3. Google Cloud Storage
* **Storage Space**:
  * Assuming 10,000 original images (~15 GB) + cached resized copies (~5 GB) = 20 GB total.
  * Charged at $0.02 per GB-month.
  * **Cost**: `20 * $0.02 = $0.40`
* **Class A Operations (Writes)**:
  * Writing resized images back to GCS (4 million operations).
  * Charged at $0.005 per 1,000 operations.
  * **Cost**: `4,000 * $0.005 = $20.00`
* **Class B Operations (Reads)**:
  * Reading original images to perform resizing (4 million operations).
  * Charged at $0.0004 per 1,000 operations.
  * **Cost**: `4,000 * $0.0004 = $1.60`
* **Subtotal**: **$22.00**

---

## Cost Optimization Strategies
1. **Maximize Cache TTL**: Set the `CACHE_CONTROL` header to a long duration (e.g., 1 year, which is our default). This keeps the Cache Hit Rate as close to 99% as possible.
2. **CDN Interconnection**: If you route traffic through a third-party CDN (like Cloudflare or Fastly) in front of Google Cloud, you can leverage Google's CDN Interconnect discounts to significantly reduce egress costs.
