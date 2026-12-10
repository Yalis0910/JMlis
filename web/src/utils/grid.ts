import { useAppStore, type GridDensity } from '../stores/useAppStore';

const GRID_CLASSES: Record<GridDensity, string> = {
  auto: 'grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5',
  comfortable: 'grid grid-cols-2 sm:grid-cols-2 md:grid-cols-3 lg:grid-cols-4 gap-4 sm:gap-5',
  compact: 'grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 lg:grid-cols-6 gap-2.5 sm:gap-4',
  dense: 'grid grid-cols-4 sm:grid-cols-5 md:grid-cols-6 lg:grid-cols-7 gap-2 sm:gap-3',
};

export function sanitizeGridDensity(value: unknown): GridDensity {
  if (value === 'comfortable' || value === 'compact' || value === 'dense') {
    return value;
  }
  return 'auto';
}

export function getComicGridClass(density?: GridDensity | null): string {
  return GRID_CLASSES[sanitizeGridDensity(density)];
}

export function useComicGrid() {
  const raw = useAppStore((s) => s.gridDensity);
  const density = sanitizeGridDensity(raw);
  return {
    density,
    gridClass: GRID_CLASSES[density],
  };
}
