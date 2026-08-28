# Stage 14: PlaywrightAuditor Docker Integration

本配置将 aiguide_python 的 PlaywrightAuditor 与 aiguide_crawler 的 Docker 环境集成。

## 目录結構

```
aiguide_python/
├── docker/
│   ├── Dockerfile.auditor          # PlaywrightAuditor 測試容器
│   ├── docker-compose.yaml         # 完整測試環境編排
│   └── .dockerignore
└── tests/
    └── test_playwright_auditor.py  # 執行於容器內
```

## 快速開始

### 1. 構建並啟動環境

```bash
cd "$(git rev-parse --show-toplevel)"
docker-compose -f docker/docker-compose.yaml up -d
```

### 2. 運行 PlaywrightAuditor 測試

```bash
# 進入容器
docker exec -it aiguide-auditor bash

# 運行測試
python -m unittest tests.test_playwright_auditor -v
```

### 3. 對 Faveo 應用進行審計

```bash
# 查看 Faveo 應用狀態
curl http://localhost:8000/

# 運行集成測試
python examples/playwright_auditor_example.py
```

## Docker 服務

### aiguide-faveo (PHP/Apache)
- Host: http://localhost:8000/
- 角色：提供測試目標應用
- 來自：aiguide_crawler/faveo-helpdesk

### aiguide-auditor (Python/Playwright)
- 角色：執行 PlaywrightAuditor 測試
- 依賴：aiguide-faveo
- 功能：雙路信號監聽、狀態轉譯、錯誤分類

## 環境變數

```bash
# 設定 Playwright 超時
PLAYWRIGHT_TIMEOUT_MS=5000

# 啟用 Headless 模式
PLAYWRIGHT_HEADLESS=1

# 設定 Faveo 應用 URL
FAVEO_URL=http://aiguide-faveo:80
```

## 測試場景

容器已預配置以下測試案例：

1. **登入成功** - 驗證 Network + Visual 訊號
2. **密碼錯誤** - 測試錯誤分類與恢復建議
3. **帳號鎖定** - 驗證狀態轉譯邏輯
4. **超時處理** - 測試 5 秒無訊號判定
5. **API 錯誤** - 驗證 HTTP 狀態碼解析

## 與 aiguide_crawler 的集成

aiguide_python 容器可以：

✅ 連接到 Faveo 應用測試表單填充  
✅ 監聽 HTTP 回應和 DOM 變化  
✅ 進行雙路訊號判定  
✅ 生成自動恢復建議  

## 清理環境

```bash
docker-compose -f docker/docker-compose.yaml down
docker volume prune
```

## 故障排除

### 容器無法連接到 Faveo
```bash
docker-compose -f docker/docker-compose.yaml logs aiguide-faveo
```

### Playwright 超時
調整 PLAYWRIGHT_TIMEOUT_MS 環境變數

### 權限問題
```bash
docker-compose -f docker/docker-compose.yaml exec aiguide-auditor chmod +x /src/tests
```

## 相關文檔

- [PlaywrightAuditor 技術文檔](../docs/stage14/STAGE14_PLAYWRIGHT_AUDITOR.md)
- [Faveo 應用文檔](../../aiguide_crawler)
- [Docker Compose 參考](https://docs.docker.com/compose/)
