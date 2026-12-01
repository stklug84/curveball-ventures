/**
 * Advent calendar behavior for /advent/ (progressive enhancement).
 *
 * Jekyll renders every door as a <button> in #advent-grid and the content of
 * every door as <template id="door-N">, both from _data/advent.yml. This
 * module
 *   - decides which doors may open: door N unlocks at 00:00 on N December in
 *     the calendar's time zone (data-timezone), whatever the device's zone;
 *   - shows a door's content in the native modal <dialog>, which brings focus
 *     trapping, Esc to close, an inert page behind it and focus return;
 *   - remembers opened doors per browser in localStorage (data-storage-key);
 *   - keeps only http(s) and mailto links in door content and opens links to
 *     other sites in a new tab, announced to screen readers.
 *
 * No HTML is built from strings: content is cloned from <template> elements
 * and text is set through textContent, so the page runs under a strict
 * Content-Security-Policy without 'unsafe-inline'.
 */

const DOORS = 24;
const LINK_PROTOCOLS = new Set(['http:', 'https:', 'mailto:']);
const DAY_MS = 24 * 60 * 60 * 1000;
const REFRESH_MS = 60 * 1000;
const TOAST_MS = 4500;

const root = document.getElementById('advent');
const grid = document.getElementById('advent-grid');
const statusLine = document.getElementById('advent-status');
const toast = document.getElementById('advent-toast');
const dialog = document.getElementById('door-dialog');
const dialogKicker = document.getElementById('door-dialog-kicker');
const dialogTitle = document.getElementById('door-dialog-title');
const dialogBody = document.getElementById('door-dialog-body');

// Resolved once, before any door content is inserted into the page, so an id
// inside that content (e.g. a heading's auto-id "door-5") cannot shadow a
// template the way a later document.getElementById() lookup could.
const templates = new Map(
  Array.from(document.querySelectorAll('template[id^="door-"]'), (template) => [template.id, template]),
);

const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const dayAndMonth = new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'long', timeZone: 'UTC' });

/** Parses `YYYY-MM-DD`; returns null when the value is missing or not a real date. */
function parseIsoDate(value) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value ?? '');
  if (match === null) {
    return null;
  }
  const [year, month, day] = match.slice(1).map(Number);
  const probe = new Date(Date.UTC(year, month - 1, day));
  if (probe.getUTCMonth() !== month - 1 || probe.getUTCDate() !== day) {
    return null;
  }
  return { year, month, day };
}

/** Today's date in an IANA time zone; falls back to the device's date. */
function todayIn(timeZone) {
  const now = new Date();
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: 'numeric',
      day: 'numeric',
    }).formatToParts(now);
    const pick = (type) => Number(parts.find((part) => part.type === type)?.value);
    return { year: pick('year'), month: pick('month'), day: pick('day') };
  } catch {
    // RangeError: the configured time zone is unknown to this browser.
    return { year: now.getFullYear(), month: now.getMonth() + 1, day: now.getDate() };
  }
}

/** Highest door number that may be opened on `today`; 0 before 1 December. */
function unlockedThrough(today, year) {
  if (today.year !== year) {
    return today.year > year ? DOORS : 0;
  }
  return today.month === 12 ? Math.min(today.day, DOORS) : 0;
}

function daysBetween(from, to) {
  return Math.round(
    (Date.UTC(to.year, to.month - 1, to.day) - Date.UTC(from.year, from.month - 1, from.day)) / DAY_MS,
  );
}

function readConfig(element) {
  const { year, timezone, storageKey, revealAll } = element.dataset;
  const preview = revealAll === 'true';
  // Date simulation for reviewers (?today=YYYY-MM-DD) is honored on preview
  // and local builds only, so production cannot be skipped ahead by URL.
  const simulated = preview ? parseIsoDate(new URLSearchParams(window.location.search).get('today')) : null;
  return {
    year: Number.parseInt(year ?? '', 10),
    timeZone: timezone || undefined,
    storageKey: storageKey || 'advent',
    revealAll: preview && simulated === null,
    simulated,
  };
}

function loadOpened(key) {
  try {
    const stored = JSON.parse(window.localStorage.getItem(key) ?? '[]');
    if (Array.isArray(stored)) {
      return new Set(stored.filter((day) => Number.isInteger(day) && day >= 1 && day <= DOORS));
    }
  } catch {
    // Unreadable or unavailable storage: start without opened doors.
  }
  return new Set();
}

function saveOpened(key, opened) {
  try {
    window.localStorage.setItem(key, JSON.stringify([...opened].sort((a, b) => a - b)));
  } catch {
    // Storage can be disabled (private browsing, quota); the calendar still works.
  }
}

/**
 * Prepares the links of a door's content before it is shown: a link with
 * any other scheme (javascript:, data:, ...) is unwrapped to plain text, and
 * a link to another site opens in a new tab without leaking the referrer.
 */
function prepareLinks(content) {
  for (const anchor of content.querySelectorAll('a[href]')) {
    let url = null;
    try {
      url = new URL(anchor.getAttribute('href') ?? '', document.baseURI);
    } catch {
      // Not a parsable URL: treated like a forbidden scheme below.
    }
    if (url === null || !LINK_PROTOCOLS.has(url.protocol)) {
      anchor.replaceWith(...anchor.childNodes);
    } else if (url.protocol !== 'mailto:' && url.origin !== window.location.origin) {
      anchor.target = '_blank';
      anchor.rel = 'noopener noreferrer';
      const hint = document.createElement('span');
      hint.className = 'visually-hidden';
      hint.textContent = ' (opens in a new tab)';
      anchor.append(hint);
    }
  }
}

function startCalendar() {
  const config = readConfig(root);
  let opened = loadOpened(config.storageKey);
  let state = computeState();
  let lastDoor = null;
  let toastTimer = 0;

  function computeState() {
    const today = config.simulated ?? todayIn(config.timeZone);
    const isAdvent = today.year === config.year && today.month === 12 && today.day <= DOORS;
    return {
      today,
      through: config.revealAll ? DOORS : unlockedThrough(today, config.year),
      todayDoor: isAdvent ? today.day : 0,
    };
  }

  function doorDate(day) {
    return dayAndMonth.format(Date.UTC(config.year, 11, day));
  }

  function describeDoor(day, unlocked, isToday, isOpened) {
    if (!unlocked) {
      return `Door ${day}, opens on ${doorDate(day)}`;
    }
    const notes = [isToday ? "today's door" : '', isOpened ? 'opened' : ''].filter(Boolean);
    return [`Door ${day}`, ...notes].join(', ');
  }

  function statusText() {
    const { today, through, todayDoor } = state;
    const count = [...opened].filter((day) => day <= through).length;
    if (config.revealAll) {
      return `Preview: all ${DOORS} doors are unlocked, ${count} opened in this browser.`;
    }
    if (through === 0) {
      const days = daysBetween(today, { year: config.year, month: 12, day: 1 });
      return days === 1 ? 'The first door opens tomorrow.' : `The first door opens in ${days} days.`;
    }
    if (todayDoor === DOORS) {
      return 'Christmas Eve: the last door is open. Merry Christmas!';
    }
    if (through === DOORS) {
      return `Merry Christmas! All ${DOORS} doors are open, ${count} of them opened in this browser.`;
    }
    return `Door ${through} is waiting for you. ${count} of ${DOORS} doors opened.`;
  }

  function render() {
    const { through, todayDoor } = state;
    for (const door of grid.querySelectorAll('button.door')) {
      const day = Number(door.dataset.day);
      const unlocked = day <= through;
      const isToday = day === todayDoor;
      const isOpened = unlocked && opened.has(day);
      door.setAttribute('aria-disabled', String(!unlocked));
      door.classList.toggle('is-today', isToday);
      door.classList.toggle('is-opened', isOpened);
      const label = door.querySelector('.door__label');
      if (label !== null) {
        label.textContent = describeDoor(day, unlocked, isToday, isOpened);
      }
    }
    if (statusLine !== null) {
      statusLine.textContent = statusText();
    }
  }

  function refresh() {
    opened = loadOpened(config.storageKey);
    state = computeState();
    render();
  }

  function announce(message) {
    if (toast === null) {
      return;
    }
    window.clearTimeout(toastTimer);
    toast.textContent = '';
    // Set the text on the next frame so screen readers repeat an identical message.
    window.requestAnimationFrame(() => {
      toast.textContent = message;
    });
    toastTimer = window.setTimeout(() => {
      toast.textContent = '';
    }, TOAST_MS);
  }

  function nudge(door) {
    if (reducedMotion.matches || typeof door.animate !== 'function') {
      return;
    }
    door.animate(
      [
        { transform: 'rotate(0deg)' },
        { transform: 'rotate(-3deg)' },
        { transform: 'rotate(3deg)' },
        { transform: 'rotate(-1.5deg)' },
        { transform: 'rotate(0deg)' },
      ],
      { duration: 420, easing: 'ease-in-out' },
    );
  }

  function openDoor(door) {
    const day = Number(door.dataset.day);
    const template = templates.get(`door-${day}`);
    if (template === undefined) {
      announce(`Door ${day} is still being wrapped. Please come back a little later.`);
      return;
    }
    dialogKicker.textContent = template.dataset.kicker ?? `Door ${day}`;
    dialogTitle.textContent = template.dataset.title ?? '';
    dialogTitle.lang = template.dataset.titleLang || 'en';
    const content = template.content.cloneNode(true);
    prepareLinks(content);
    dialogBody.replaceChildren(content);
    lastDoor = door;
    dialog.showModal();
    dialog.scrollTop = 0;
    opened.add(day);
    saveOpened(config.storageKey, opened);
    render();
  }

  grid.addEventListener('click', (event) => {
    const door = event.target instanceof Element ? event.target.closest('button.door') : null;
    if (door === null) {
      return;
    }
    if (door.getAttribute('aria-disabled') === 'true') {
      const day = Number(door.dataset.day);
      nudge(door);
      announce(`Patience! Door ${day} opens on ${doorDate(day)}.`);
      return;
    }
    openDoor(door);
  });

  // Light dismiss for browsers without <dialog closedby="any">: a click on
  // the backdrop is dispatched to the dialog itself, outside its box.
  dialog.addEventListener('click', (event) => {
    if (event.target !== dialog) {
      return;
    }
    const box = dialog.getBoundingClientRect();
    const inside =
      event.clientX >= box.left &&
      event.clientX <= box.right &&
      event.clientY >= box.top &&
      event.clientY <= box.bottom;
    if (!inside) {
      dialog.close();
    }
  });

  dialog.addEventListener('close', () => {
    lastDoor?.focus();
  });

  // Doors unlock at midnight: re-evaluate when the tab becomes visible again,
  // when another tab opened a door, and once a minute while the page is open.
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') {
      refresh();
    }
  });
  window.addEventListener('storage', (event) => {
    if (event.key === config.storageKey) {
      refresh();
    }
  });
  window.setInterval(refresh, REFRESH_MS);

  render();
}

if (
  root !== null &&
  grid !== null &&
  dialog instanceof HTMLDialogElement &&
  dialogKicker !== null &&
  dialogTitle !== null &&
  dialogBody !== null
) {
  startCalendar();
}
