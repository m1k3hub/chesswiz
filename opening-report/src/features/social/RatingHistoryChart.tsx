import { useEffect, useMemo, useRef, useState } from 'react';
import { Chart, registerables, type ActiveElement, type ChartEvent } from 'chart.js';
import {
  PERF_META,
  PERF_ORDER,
  formatShortDate,
  type PerfKey,
  type RatingHistoryPoint,
} from './socialApi';
import './social.css';

Chart.register(...registerables);

export interface RatingHistoryChartProps {
  history: Record<PerfKey, RatingHistoryPoint[]> | null;
  selectedPerf: PerfKey;
  onSelectPerf: (perf: PerfKey) => void;
  loading?: boolean;
  error?: string | null;
  onOpenMatch?: (matchId: string) => void;
}

function readIsLightTheme(): boolean {
  if (typeof document === 'undefined' || !document.body) return false;
  return document.body.getAttribute('data-theme') === 'light';
}

export function RatingHistoryChart({
  history,
  selectedPerf,
  onSelectPerf,
  loading = false,
  error = null,
  onOpenMatch,
}: RatingHistoryChartProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const chartRef = useRef<Chart | null>(null);
  const [isLight, setIsLight] = useState<boolean>(readIsLightTheme);

  // React to live dark/light theme toggles on <body data-theme="...">.
  useEffect(() => {
    if (typeof document === 'undefined' || !document.body || typeof MutationObserver === 'undefined') {
      return;
    }
    const observer = new MutationObserver(() => {
      setIsLight(readIsLightTheme());
    });
    observer.observe(document.body, {
      attributes: true,
      attributeFilter: ['data-theme'],
    });
    return () => observer.disconnect();
  }, []);

  const points = useMemo<RatingHistoryPoint[]>(() => {
    const raw = history?.[selectedPerf];
    if (!Array.isArray(raw)) return [];
    return [...raw].sort((a, b) => a.ts - b.ts);
  }, [history, selectedPerf]);

  const stats = useMemo(() => {
    if (points.length === 0) return null;
    let peak = points[0].rating;
    let low = points[0].rating;
    for (const pt of points) {
      if (pt.rating > peak) peak = pt.rating;
      if (pt.rating < low) low = pt.rating;
    }
    const first = points[0].rating;
    const latest = points[points.length - 1].rating;
    return {
      latest,
      peak,
      low,
      delta: latest - first,
    };
  }, [points]);

  const meta = PERF_META[selectedPerf];

  useEffect(() => {
    if (chartRef.current) {
      chartRef.current.destroy();
      chartRef.current = null;
    }
    if (loading || error || points.length === 0) return;

    const canvas = canvasRef.current;
    if (!canvas) return;

    let ctx: CanvasRenderingContext2D | null = null;
    try {
      ctx = canvas.getContext('2d');
    } catch {
      ctx = null;
    }
    if (!ctx) return;

    const labels = points.map((pt) => formatShortDate(pt.ts));
    const values = points.map((pt) => pt.rating);
    const minVal = Math.min(...values);
    const maxVal = Math.max(...values);
    const padding = Math.max(25, Math.round((maxVal - minVal) * 0.15));

    const tickColor = isLight ? '#5b6470' : '#9ca3af';
    const gridColor = isLight ? 'rgba(26, 26, 46, 0.10)' : 'rgba(142, 148, 155, 0.16)';
    const tooltipBg = isLight ? '#1a1a2e' : '#111315';

    chartRef.current = new Chart(ctx, {
      type: 'line',
      data: {
        labels,
        datasets: [
          {
            label: `${meta.label} rating`,
            data: values,
            borderColor: meta.color,
            backgroundColor: `${meta.color}28`,
            fill: true,
            tension: 0.22,
            borderWidth: 2,
            pointRadius: points.length <= 20 ? 3.5 : 1.5,
            pointHoverRadius: 5,
            pointBackgroundColor: meta.color,
            pointBorderColor: isLight ? '#ffffff' : '#17191c',
            pointBorderWidth: 1.5,
          },
        ],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        animation: false,
        interaction: { mode: 'index', intersect: false },
        onClick: (_event: ChartEvent, elements: ActiveElement[]) => {
          if (!onOpenMatch || elements.length === 0) return;
          const idx = elements[0].index;
          const target = points[idx];
          if (target?.matchId) {
            onOpenMatch(target.matchId);
          }
        },
        plugins: {
          legend: { display: false },
          tooltip: {
            backgroundColor: tooltipBg,
            titleColor: '#f3f4f6',
            bodyColor: '#e5e7eb',
            padding: 10,
            displayColors: false,
            callbacks: {
              title: (items) => {
                const idx = items[0]?.dataIndex ?? 0;
                const pt = points[idx];
                return pt ? formatShortDate(pt.ts) : '';
              },
              label: (item) => `${meta.label}: ${item.parsed.y}`,
            },
          },
        },
        scales: {
          x: {
            grid: { display: false },
            ticks: {
              color: tickColor,
              font: { size: 11 },
              maxTicksLimit: 7,
              maxRotation: 0,
            },
          },
          y: {
            suggestedMin: Math.max(100, minVal - padding),
            suggestedMax: maxVal + padding,
            grid: { color: gridColor },
            ticks: {
              color: tickColor,
              font: { size: 11 },
              precision: 0,
            },
          },
        },
      },
    });

    return () => {
      if (chartRef.current) {
        chartRef.current.destroy();
        chartRef.current = null;
      }
    };
  }, [points, meta.color, meta.label, isLight, loading, error, onOpenMatch]);

  return (
    <section className="social-card social-chart-section" aria-label="Rating history">
      <div className="social-card-header">
        <div>
          <h2 className="social-section-title">Rating History</h2>
          <p className="social-section-subtitle">
            Track rated progression across speeds
          </p>
        </div>
        {stats && (
          <div className="social-chart-stats" aria-label={`${meta.label} rating summary`}>
            <div className="social-stat-pill">
              <span className="social-stat-label">Current</span>
              <strong>{stats.latest}</strong>
            </div>
            <div className="social-stat-pill">
              <span className="social-stat-label">Peak</span>
              <strong>{stats.peak}</strong>
            </div>
            <div className="social-stat-pill">
              <span className="social-stat-label">Low</span>
              <strong>{stats.low}</strong>
            </div>
            <div className="social-stat-pill">
              <span className="social-stat-label">Net</span>
              <strong
                className={
                  stats.delta > 0
                    ? 'social-delta-pos'
                    : stats.delta < 0
                      ? 'social-delta-neg'
                      : ''
                }
              >
                {stats.delta > 0 ? `+${stats.delta}` : String(stats.delta)}
              </strong>
            </div>
          </div>
        )}
      </div>

      <div className="social-perf-tabs" role="tablist" aria-label="Rating history speed">
        {PERF_ORDER.map((perf) => {
          const perfMeta = PERF_META[perf];
          const count = history?.[perf]?.length ?? 0;
          const active = perf === selectedPerf;
          return (
            <button
              key={perf}
              type="button"
              role="tab"
              aria-selected={active}
              className={`social-perf-tab${active ? ' active' : ''}`}
              onClick={() => onSelectPerf(perf)}
            >
              <span className="social-perf-icon" aria-hidden="true">
                {perfMeta.icon}
              </span>
              <span>{perfMeta.shortLabel}</span>
              {count > 0 && <span className="social-tab-count">{count}</span>}
            </button>
          );
        })}
      </div>

      <div className="social-chart-stage">
        {loading ? (
          <div className="social-empty-state" role="status">
            Loading rating history…
          </div>
        ) : error ? (
          <div className="social-error-banner" role="alert">
            {error}
          </div>
        ) : points.length === 0 ? (
          <div className="social-empty-state" data-testid="rating-history-empty">
            No rated {meta.label} rating history yet. Play rated {meta.label} games to plot your
            progression.
          </div>
        ) : (
          <div className="social-chart-canvas-wrap">
            <canvas
              ref={canvasRef}
              aria-label={`${meta.label} rating progression chart`}
              data-testid="rating-history-canvas"
            />
          </div>
        )}
      </div>
    </section>
  );
}

export default RatingHistoryChart;
