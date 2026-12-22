# Blind Vision Assistant — Yapay Zeka Eğitimi ve Model Kuralları

Bu çalışma alanında (Blind Vision Assistant) yapılacak tüm yapay zeka / derin öğrenme eğitimlerinde aşağıdaki kurallar varsayılan olarak uygulanır:

1. **Doğrudan Google Colab Üzerinden Eğitim:**
   - Tüm YOLO / nesne tanıma ve derin öğrenme eğitimleri yerel bilgisayar yerine doğrudan **Google Colab GPU** ortamında (`colab-mcp` bağlantısı veya `ai-pipeline/blindvision_colab_training.ipynb` üzerinden) çalıştırılır.

2. **Otonom En İyi Hiperparametre Seçimi:**
   - Kullanıcıya epoch, batch size, learning rate, optimizer, augmentation gibi teknik ayarlar için gereksiz soru sorulmaz; veri seti boyutuna ve Colab GPU tipine (T4/L4/A100) göre en uygun önerilen ayarlar doğrudan uygulanır:
     - Mobil gerçek zamanlı çıkarım için varsayılan mimari: `yolo11n.pt` veya `yolo11s.pt` (mevcut Android hattı uyumluluğu gerektiğinde `yolov8n.pt` / `yolov8s.pt`).
     - Çözünürlük ve eğitim: `imgsz=640`, `amp=True`, `optimizer="auto"`, `cos_lr=True`, `patience=20`, GPU belleğine uygun otomatik batch (`batch=16` veya `batch=-1`), veri setine göre `50–100` epoch.

3. **Android Teslimat Çıktısı:**
   - Eğitim bittiğinde en iyi ağırlık (`best.pt`) doğrulanır, mobil cihazda yüksek hız için **FP16 TFLite** (`format="tflite"`, `half=True`, `imgsz=640`) formatına dönüştürülür ve Türkçe sınıf etiketleri (`labels.txt`, UTF-8) ile birlikte `android-app/app/src/main/assets/` dizinine hazır şekilde yerleştirilir.
