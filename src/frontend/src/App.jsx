import './App.css'
import { useState } from 'react';

const REQUIRED_FILES = ['watched.csv', 'ratings.csv', 'diary.csv'];

function EraRuler({ oldest, newest, topDecade }) {
  const start = Math.floor(oldest / 10) * 10;
  const end = Math.floor(newest / 10) * 10 + 10;
  const span = end - start;
  const pct = (year) => ((year - start) / span) * 100;

  const decades = [];
  for (let d = start; d < end; d += 10) decades.push(d);

  return (
    <div
      className="ruler"
      role="img"
      aria-label={`Timeline from ${start} to ${end}: your films run from ${oldest} to ${newest}, most of them from the ${topDecade}s.`}
    >
      <div className="ruler-track" aria-hidden="true">
        {decades.map((d) => (
          <span
            key={d}
            className={`decade${d === topDecade ? ' is-top' : ''}${d % 20 === 0 ? ' is-major' : ''}`}
            style={{ left: `${pct(d)}%`, width: `${(10 / span) * 100}%` }}
          >
            <span className="decade-label">{d}</span>
          </span>
        ))}
        <span
          className="ruler-span"
          style={{ left: `${pct(oldest)}%`, width: `${pct(newest + 1) - pct(oldest)}%` }}
        />
      </div>
    </div>
  );
}

function Results({ stats }) {
  const { totalMovies, avgRating, topDecade, topCount, topDay, oldestYear, newestYear } = stats;

  if (!totalMovies || !oldestYear) {
    return (
      <section className="results" aria-live="polite">
        <p>watched.csv has no films with a release year, so there is nothing to count yet.</p>
      </section>
    );
  }

  // Counts get thousands separators; years must not ("1,927")
  const n = (value) => <strong className="figure">{value.toLocaleString('en-US')}</strong>;
  const year = (value) => <strong className="figure">{value}</strong>;

  return (
    <section className="results" aria-live="polite">
      <h2>Your films</h2>
      <p className="lead">
        {n(totalMovies)} films, released between {year(oldestYear)} and {year(newestYear)}.
      </p>
      <EraRuler oldest={oldestYear} newest={newestYear} topDecade={topDecade} />
      <p>
        Most of them come from the {year(topDecade)}s: {n(topCount)} films.{' '}
        {avgRating > 0
          ? <>You rate them {n(avgRating)} out of 5 on average.</>
          : <>You haven&apos;t rated any yet.</>}{' '}
        {topDay !== 'Unknown' && <>You log the most films on {topDay}s.</>}
      </p>
    </section>
  );
}

function App() {
  const [displayStats, setDisplayStats] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [selected, setSelected] = useState([]);

  const validateFiles = (fileList) => {
    const files = Array.from(fileList);
    const fileNames = files.map(f => f.name.toLowerCase());
    const maxSize = 2 * 1024 * 1024;

    if (files.length === 0) return "Choose watched.csv, ratings.csv and diary.csv from your export.";
    if (files.length !== 3) return `You chose ${files.length} files. Choose exactly 3: watched.csv, ratings.csv and diary.csv.`;

    for (const file of files) {
      if (!file.name.endsWith('.csv')) return `"${file.name}" isn't a CSV file. Choose the CSV files from your export.`;
      if (file.size > maxSize) return `"${file.name}" is over 2 MB, the largest file this tool accepts.`;
    }

    const missingFiles = REQUIRED_FILES.filter(name => !fileNames.includes(name));
    if (missingFiles.length > 0) return `Still missing: ${missingFiles.join(', ')}.`;

    return null;
  };

  const getErrorMessage = (status) => {
    const messages = {
      400: "One of the files isn't in the format Letterboxd exports. Choose the original CSV files.",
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

  const handleUpload = async (e) => {
    e.preventDefault();
    setLoading(true);
    setError("");

    const fileInput = e.target.elements.files;
    const validationError = validateFiles(fileInput.files);
    if (validationError) {
      setError(validationError);
      setLoading(false);
      return;
    }

    const formData = new FormData();
    for (let i = 0; i < fileInput.files.length; i++) {
      formData.append("files", fileInput.files[i]);
    }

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
        const message = getErrorMessage(response.status);
        setError(message);
        return;
      }

      const data = await response.json();
      setDisplayStats(data);
    } catch (err) {
      clearTimeout(timeoutId);
      if (err.name === 'AbortError') {
        setError("The upload took longer than 30 seconds and was stopped. Try again.");
      } else {
        setError("Couldn't reach the stats service. Check your connection and try again.");
      }
    } finally {
      setLoading(false);
      setSelected([]);
      e.target.reset();
    }
  };

  return (
    <main className="page">
      <header className="masthead">
        <h1>BoxdMetrics</h1>
        <p>
          Your Letterboxd history, counted. Export your data from your Letterboxd
          settings, unzip it, and choose these three files.
        </p>
      </header>

      <form onSubmit={handleUpload} className="upload">
        <ul className="file-list">
          {REQUIRED_FILES.map((name) => {
            const ready = selected.includes(name);
            return (
              <li key={name} className={ready ? 'is-ready' : undefined}>
                {name}
                <span className="visually-hidden">{ready ? ', chosen' : ', not chosen yet'}</span>
              </li>
            );
          })}
        </ul>

        <div className="actions">
          <input
            type="file"
            name="files"
            multiple
            accept=".csv"
            id="file-upload"
            className="visually-hidden"
            onChange={(e) => setSelected(Array.from(e.target.files, f => f.name.toLowerCase()))}
          />
          <label htmlFor="file-upload" className="button button-quiet">Choose files</label>
          <button type="submit" disabled={loading} className="button">
            {loading ? "Counting…" : "Count my films"}
          </button>
        </div>
      </form>

      {error && (
        <p className="error" role="alert">{error}</p>
      )}

      {displayStats && !error && <Results stats={displayStats} />}
    </main>
  )
}

export default App
