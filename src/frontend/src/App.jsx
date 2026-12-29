import './App.css'
import { useState } from 'react';

const REQUIRED_FILES = ['watched.csv', 'ratings.csv', 'diary.csv'];
const MAX_SIZE = 2 * 1024 * 1024;

function EraRuler({ oldest, newest, topDecade }) {
  const start = Math.floor(oldest / 10) * 10;
  const end = Math.floor(newest / 10) * 10 + 10;
  const span = end - start;
  const pct = (year) => ((year - start) / span) * 100;

  const decades = [];
  for (let d = start; d < end; d += 10) decades.push(d);

  return (
    <figure className="ruler">
      <div
        className="ruler-track"
        role="img"
        aria-label={`Timeline from ${start} to ${end}: your films run from ${oldest} to ${newest}, most of them from the ${topDecade}s.`}
      >
        {decades.map((d) => (
          <span
            key={d}
            aria-hidden="true"
            className={`decade${d === topDecade ? ' is-top' : ''}${d % 20 === 0 ? ' is-major' : ''}`}
            style={{ left: `${pct(d)}%`, width: `${(10 / span) * 100}%` }}
          >
            <span className="decade-label">{d}</span>
          </span>
        ))}
        <span
          aria-hidden="true"
          className="ruler-span"
          style={{ left: `${pct(oldest)}%`, width: `${pct(newest + 1) - pct(oldest)}%` }}
        />
      </div>
      <figcaption>Released between {oldest} and {newest}</figcaption>
    </figure>
  );
}

function Results({ stats }) {
  const { totalMovies, avgRating, topDecade, topCount, topDay, oldestYear, newestYear } = stats;

  if (!totalMovies || !oldestYear) {
    return (
      <section className="results" aria-live="polite">
        <p className="empty">watched.csv has no films with a release year, so there is nothing to count yet.</p>
      </section>
    );
  }

  const figures = [
    { value: totalMovies.toLocaleString('en-US'), label: 'films watched' },
    { value: avgRating > 0 ? avgRating.toFixed(2) : '–', label: avgRating > 0 ? 'average rating out of 5' : 'no ratings yet' },
    // Years are plain numbers: no thousands separator
    { value: `${topDecade}s`, label: `favourite decade, ${topCount.toLocaleString('en-US')} films` },
    { value: topDay !== 'Unknown' ? topDay : '–', label: 'day you log the most' },
  ];

  return (
    <section className="results" aria-live="polite">
      <h2 className="visually-hidden">Your stats</h2>
      <dl className="figures">
        {figures.map(({ value, label }) => (
          <div key={label}>
            <dt>{label}</dt>
            <dd>{value}</dd>
          </div>
        ))}
      </dl>
      <EraRuler oldest={oldestYear} newest={newestYear} topDecade={topDecade} />
    </section>
  );
}

function App() {
  const [displayStats, setDisplayStats] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [files, setFiles] = useState({});
  const [dragging, setDragging] = useState(false);

  const ready = REQUIRED_FILES.every(name => files[name]);

  // Keeps only the three files the API reads, so the whole unzipped export can be dropped at once
  const addFiles = (fileList) => {
    const picked = Array.from(fileList).filter(f => REQUIRED_FILES.includes(f.name.toLowerCase()));
    if (picked.length === 0) {
      setError("None of those files is watched.csv, ratings.csv or diary.csv. Use the files from your Letterboxd export.");
      return;
    }
    setError("");
    setFiles(prev => ({ ...prev, ...Object.fromEntries(picked.map(f => [f.name.toLowerCase(), f])) }));
  };

  const validateFiles = (list) => {
    if (list.length !== 3) return "Add watched.csv, ratings.csv and diary.csv from your export.";
    for (const file of list) {
      if (file.size > MAX_SIZE) return `"${file.name}" is over 2 MB, the largest file this tool accepts.`;
    }
    return null;
  };

  const getErrorMessage = (status, detail) => {
    if (status === 400 && typeof detail === "string") return detail;
    const messages = {
      400: "One of the files isn't in the format Letterboxd exports. Use the original CSV files.",
      401: "The upload was refused. Refresh the page and try again.",
      403: "The upload was refused. Refresh the page and try again.",
      404: "The stats service can't be reached right now. Try again later.",
      413: "A file is over 2 MB, the largest file this tool accepts.",
      429: "Too many uploads in a minute. Wait 60 seconds and try again.",
      500: "The files arrived but couldn't be processed. Try again later.",
      502: "The stats service is down. Try again later.",
      503: "The stats service is busy. Try again in a moment.",
      504: "The stats service took too long to answer. Try again."
    };
    return messages[status] || `The upload failed with error ${status}. Try again.`;
  };

  const handleDrop = (e) => {
    e.preventDefault();
    setDragging(false);
    addFiles(e.dataTransfer.files);
  };

  const handleUpload = async (e) => {
    e.preventDefault();
    const list = Object.values(files);
    const validationError = validateFiles(list);
    if (validationError) {
      setError(validationError);
      return;
    }

    setLoading(true);
    setError("");

    const formData = new FormData();
    // The API matches exact lowercase names, but addFiles accepts any case
    for (const file of list) formData.append("files", file, file.name.toLowerCase());

    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 30000);

    try {
      const response = await fetch(import.meta.env.VITE_API_URL, {
        method: "POST",
        headers: { 'X-API-Key': import.meta.env.VITE_API_KEY },
        body: formData,
        signal: controller.signal
      });

      clearTimeout(timeoutId);

      if (!response.ok) {
        const body = await response.json().catch(() => null);
        setError(getErrorMessage(response.status, body?.detail));
        return;
      }

      const data = await response.json();
      setDisplayStats(data);
      setFiles({});
    } catch (err) {
      clearTimeout(timeoutId);
      if (err.name === 'AbortError') {
        setError("The upload took longer than 30 seconds and was stopped. Try again.");
      } else {
        setError("Couldn't reach the stats service. Check your connection and try again.");
      }
    } finally {
      setLoading(false);
    }
  };

  return (
    <main className="page">
      <header className="masthead">
        <h1>BoxdMetrics</h1>
        <p>See your Letterboxd history at a glance. Export your data from your Letterboxd settings, unzip it, and add the files below.</p>
      </header>

      <form onSubmit={handleUpload} className="upload">
        <label
          htmlFor="file-upload"
          className={`dropzone${dragging ? ' is-dragging' : ''}`}
          onDragOver={(e) => { e.preventDefault(); setDragging(true); }}
          onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget)) setDragging(false); }}
          onDrop={handleDrop}
        >
          <input
            type="file"
            id="file-upload"
            multiple
            accept=".csv"
            className="visually-hidden"
            onChange={(e) => { addFiles(e.target.files); e.target.value = ''; }}
          />
          <span className="dropzone-title">Drop your export files here</span>
          <span className="dropzone-hint">or <span className="link">choose them</span>. Only the three below are used.</span>

          <ul className="file-chips">
            {REQUIRED_FILES.map((name) => (
              <li key={name} className={files[name] ? 'is-ready' : undefined}>
                {name}
                <span className="visually-hidden">{files[name] ? ', added' : ', not added yet'}</span>
              </li>
            ))}
          </ul>
        </label>

        <button type="submit" disabled={!ready || loading} className="button">
          {loading ? <><span className="leader" aria-hidden="true" />Counting…</> : "Show my stats"}
        </button>
      </form>

      {error && (
        <p className="error" role="alert">{error}</p>
      )}

      {displayStats && !error && <Results stats={displayStats} />}
    </main>
  )
}

export default App
