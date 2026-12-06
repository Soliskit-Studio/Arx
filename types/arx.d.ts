// Shapes shared by the served browser scripts. This file is not served; it
// only gives logic.js and app.js their types.
interface DateParts {
  year: number;
  month: number;
  day: number;
}
interface TimeParts {
  hour?: number;
  minute: number;
}
type SectionLabel =
  { kind: "named"; name: string } | { kind: "unknown"; reason: string };
type SectionFilter =
  { kind: "all" } | { kind: "unknown" } | { kind: "named"; name: string };
interface RowId {
  id: string;
}
interface SectionGroup<Row extends RowId = RowId> {
  title: string;
  label: SectionLabel | null;
  rows: Row[];
}

type DateFields = DateParts & {
  hour?: number;
  minute?: number;
  timeZone?: string;
};
interface Fields {
  title: string;
  notes?: string;
  url?: string;
  location?: string;
  priority: number;
  completed: boolean;
  due?: DateFields;
  start?: DateFields;
  alarms: unknown[];
  repeats: unknown[];
}
interface Item {
  id: string;
  fields: Fields;
  unsupportedAlarms?: boolean;
}
interface ListInfo {
  id: string;
  title: string;
  writable: boolean;
}
interface Rights {
  read: boolean;
  manage: boolean;
  delete: boolean;
  lists: string[];
}
interface ReturnFocus {
  itemId?: string;
  action?: string;
}
type TextField = "title" | "notes" | "url" | "location";

declare const ArxLogic: {
  formatDate: (d: DateParts) => string;
  formatTime: (d: Partial<TimeParts>) => string;
  validSession: (state: unknown) => boolean;
  validateAdvancedJSON: (alarms: unknown, repeats: unknown) => void;
  sectionLabel: (sections: unknown, id: string) => SectionLabel;
  sectionText: (label: SectionLabel) => string;
  sectionChoices: (rows: RowId[], sections: unknown) => SectionFilter[];
  arrangeBySection: <Row extends RowId>(
    rows: Row[],
    sections: unknown,
    filter: SectionFilter | null | undefined,
    grouped: boolean,
  ) => SectionGroup<Row>[];
};
