import { Redirect } from "expo-router";

/**
 * The tab bar's New task button. It is never selected (the bar opens the
 * New task sheet instead), so reaching it by a link goes to the sheet.
 */
export default function NewTaskTab() {
  return <Redirect href="/new-session" />;
}
