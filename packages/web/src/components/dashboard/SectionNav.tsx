import { useEffect, useState } from "react";
import { cn } from "@/lib/utils";

export type SectionNavItem = {
  id: string;
  label: string;
};

interface SectionNavProps {
  sections: SectionNavItem[];
  className?: string;
}

// Right-edge section navigator. Collapsed it's a column of ticks (active one widened by a
// scroll-spy); on hover it expands into a labelled list that smooth-scrolls on click. Purely a
// nav aid, visually hidden from the a11y flow but links stay keyboard reachable.
export function SectionNav({ sections, className }: SectionNavProps) {
  const [activeId, setActiveId] = useState<string | null>(sections[0]?.id ?? null);

  // Scroll-spy driven by scroll position (not an IntersectionObserver band, which leaves a dead
  // zone where a short trailing section never activates). Active = the last section whose top
  // crossed ~25% down the viewport; at the scroll bottom the last section always wins.
  useEffect(() => {
    const getEls = () =>
      sections
        .map((s) => document.getElementById(s.id))
        .filter((el): el is HTMLElement => el != null);
    if (getEls().length === 0) return;

    // Find the actual scrollable ancestor (the element that has a scrollbar), falling back to
    // the window. Querying for <main> is unreliable — the scroller may be a different element.
    const findScroller = (): HTMLElement | null => {
      let node: HTMLElement | null = getEls()[0]?.parentElement ?? null;
      while (node) {
        const style = getComputedStyle(node);
        const scrolls = /(auto|scroll|overlay)/.test(style.overflowY);
        if (scrolls && node.scrollHeight > node.clientHeight + 1) return node;
        node = node.parentElement;
      }
      return null;
    };

    const scroller = findScroller();
    let raf = 0;

    const compute = () => {
      raf = 0;
      const els = getEls();
      if (els.length === 0) return;

      const viewportTop = scroller ? scroller.getBoundingClientRect().top : 0;
      const viewportH = scroller ? scroller.clientHeight : window.innerHeight;

      // Bottom of the scroll range → force the last section.
      if (scroller) {
        const atBottom = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 4;
        if (atBottom) {
          setActiveId(els[els.length - 1].id);
          return;
        }
      }

      const line = viewportTop + viewportH * 0.25;
      let current = els[0];
      for (const el of els) {
        if (el.getBoundingClientRect().top <= line) current = el;
      }
      setActiveId(current.id);
    };

    const onScroll = () => {
      if (raf) return;
      raf = requestAnimationFrame(compute);
    };

    const target: HTMLElement | Window = scroller ?? window;
    target.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onScroll, { passive: true });
    compute();

    return () => {
      if (raf) cancelAnimationFrame(raf);
      target.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", onScroll);
    };
  }, [sections]);

  const handleClick = (id: string) => {
    const el = document.getElementById(id);
    if (!el) return;
    el.scrollIntoView({ behavior: "smooth", block: "start" });
    setActiveId(id);
  };

  if (sections.length === 0) return null;

  return (
    <nav
      aria-label="Page sections"
      className={cn(
        "group fixed right-2 top-1/2 z-30 hidden -translate-y-1/2 lg:block",
        className,
      )}
    >
      {/* Collapsed ticks — fade out as the labelled list fades in on hover/focus. */}
      <div className="flex flex-col items-end gap-2 py-2 pr-1 transition-opacity duration-150 group-hover:opacity-0 group-focus-within:opacity-0">
        {sections.map((s) => (
          <span
            key={s.id}
            className={cn(
              "h-0.5 rounded-full bg-muted-foreground/40 transition-all",
              activeId === s.id ? "w-5 bg-foreground/80" : "w-3",
            )}
          />
        ))}
      </div>

      {/* Expanded list — absolutely positioned over the ticks, shown on hover/focus. */}
      <div className="pointer-events-none absolute right-0 top-1/2 -translate-y-1/2 opacity-0 transition-opacity duration-150 group-hover:pointer-events-auto group-hover:opacity-100 group-focus-within:pointer-events-auto group-focus-within:opacity-100">
        <ul className="min-w-52 space-y-0.5 rounded-xl border bg-popover/95 p-2 shadow-lg backdrop-blur">
          {sections.map((s) => (
            <li key={s.id}>
              <button
                type="button"
                onClick={() => handleClick(s.id)}
                className={cn(
                  "w-full rounded-lg px-3 py-2 text-left text-sm transition-colors",
                  activeId === s.id
                    ? "bg-accent font-medium text-foreground"
                    : "text-muted-foreground hover:bg-accent/60 hover:text-foreground",
                )}
              >
                {s.label}
              </button>
            </li>
          ))}
        </ul>
      </div>
    </nav>
  );
}
