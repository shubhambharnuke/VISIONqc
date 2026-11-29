const API_BASE =
  typeof window !== "undefined" && !process.env.NEXT_PUBLIC_API_URL
    ? `${window.location.protocol}//${window.location.hostname}:8000`
    : process.env.NEXT_PUBLIC_API_URL || "http://localhost:8000";

export interface InspectionPrediction {
  prediction_id: string;
  predicted_class: "OK" | "DEFECTIVE";
  defect_probability: number;
  decision: "ACCEPT" | "REJECT";
  threshold_applied: number;
  model_name: string;
  model_version: string;
  inference_latency_ms: number;
  has_gradcam: boolean;
  gradcam_urls?: {
    original?: string;
    heatmap?: string;
    overlay?: string;
  };
  created_at?: string;
}

export interface ModelInfo {
  model_name: string;
  architecture: string;
  version: string;
  dataset_version?: string;
  threshold: number;
  defect_recall?: number;
  accuracy?: number;
  status: string;
  loaded?: boolean;
}

export async function fetchHealth() {
  const res = await fetch(`${API_BASE}/health`, { cache: "no-store" });
  if (!res.ok) throw new Error("Health check failed");
  return res.json();
}

export async function fetchActiveModel(): Promise<ModelInfo> {
  const res = await fetch(`${API_BASE}/model-info`, { cache: "no-store" });
  if (!res.ok) throw new Error("Failed to fetch active model info");
  return res.json();
}

export async function fetchInspectionHistory(limit = 20): Promise<InspectionPrediction[]> {
  const res = await fetch(`${API_BASE}/api/v1/inspection/history?limit=${limit}`, { cache: "no-store" });
  if (!res.ok) throw new Error("Failed to fetch inspection history");
  return res.json();
}

export async function predictImpeller(file: File, explain = true): Promise<InspectionPrediction> {
  const formData = new FormData();
  formData.append("file", file);
  formData.append("explain", String(explain));

  const res = await fetch(`${API_BASE}/api/v1/inspection/predict`, {
    method: "POST",
    body: formData,
  });

  if (!res.ok) {
    const error = await res.json().catch(() => ({ detail: "Inspection failed" }));
    throw new Error(error.detail || "Inspection failed");
  }

  return res.json();
}

export async function fetchExperiments() {
  const res = await fetch(`${API_BASE}/api/v1/experiments/runs`, { cache: "no-store" });
  if (!res.ok) return [];
  return res.json();
}

export async function fetchPipelines() {
  const res = await fetch(`${API_BASE}/api/v1/pipelines/runs`, { cache: "no-store" });
  if (!res.ok) return [];
  return res.json();
}

export async function fetchDatasets() {
  const res = await fetch(`${API_BASE}/api/v1/datasets/versions`, { cache: "no-store" });
  if (!res.ok) return [];
  return res.json();
}

export async function fetchMonitoringSummary() {
  const res = await fetch(`${API_BASE}/api/v1/monitoring/summary`, { cache: "no-store" });
  if (!res.ok) return null;
  return res.json();
}
