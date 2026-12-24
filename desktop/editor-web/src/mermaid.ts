// Draws Mermaid diagrams for the app, away from any page: the app runs this
// file in JavaScriptCore (Agentman/Design/DiagramEngine.swift), which has no
// document and no network, and gets each drawing back as SVG text.

import mermaid from 'mermaid'

/** The colours a diagram is drawn in, `#rrggbb`: the app's own, for its theme. */
export interface Colours {
  dark: boolean
  /** What the diagram sits on. */
  ground: string
  node: string
  edge: string
  text: string
  /** Quieter text: axes, conditions. */
  soft: string
  line: string
  group: string
  groupEdge: string
  note: string
  noteEdge: string
  /** Told apart by hue: charts, branches, tasks. */
  accents: string[]
}

/** How wide the app's font sets each letter, as Mermaid takes it: it measures
 *  text by this table, there being no page to measure it on. */
export interface FontTable {
  format: 1
  family: string
  aliases: string[]
  ascent: number
  descent: number
  lineGap: number
  regular: string
  bold: string
}

export interface Drawn {
  svg?: string
  /** Why it can't be drawn, in Mermaid's words. */
  problem?: string
  /** The line of the diagram the problem is on, from 1. */
  line?: number
}

const channel = (colour: string, at: number) => parseInt(colour.slice(at, at + 2), 16)

/** One colour with so much of another in it. */
export function mix(colour: string, other: string, share: number): string {
  return '#' + [1, 3, 5]
    .map((at) => Math.round(channel(colour, at) * (1 - share) + channel(other, at) * share).toString(16).padStart(2, '0'))
    .join('')
}

const repeat = (colours: string[], count: number) => Array.from({ length: count }, (_, i) => colours[i % colours.length])

/** Mermaid's settings for these colours. Boxes stay neutral, as the app is;
 *  colour is for what needs telling apart. */
export function settings(c: Colours, font: FontTable) {
  const wash = c.accents.map((a) => mix(c.node, a, c.dark ? 0.16 : 0.09))
  const full = c.accents.map((a) => mix(c.ground, a, c.dark ? 0.62 : 0.55))
  const urgent = c.accents[5]
  return {
    startOnLoad: false,
    theme: 'base',
    fontFamily: font.family,
    fontTables: [font],
    // Literal colours: there is no style sheet where these are drawn.
    output: { cssVariables: false },
    // A diagram can't bring a theme of its own: one made for a white page
    // couldn't be read on a dark one. Colours it gives single boxes stay, and
    // Mermaid sets dark or light words on them.
    secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'maxEdges', 'theme', 'themeVariables', 'themeCSS', 'fontFamily', 'fontTables', 'output'],
    // Boxes as wide as their words and closer together than Mermaid's own, so
    // more of a flowchart fits in a reply before it has to scroll.
    flowchart: { minNodeWidth: 60, padding: 10, rankSpacing: 40, nodeSpacing: 36 },
    state: { minNodeWidth: 60 },
    journey: { actorColours: c.accents },
    themeVariables: {
      darkMode: c.dark, background: c.ground, fontFamily: font.family, fontSize: '14px',
      strokeWidth: 1.25, clusterStrokeWidth: 1, radius: 8, dropShadow: 'none',
      primaryColor: c.node, primaryBorderColor: c.edge, primaryTextColor: c.text,
      secondaryColor: c.group, secondaryBorderColor: c.groupEdge, secondaryTextColor: c.text,
      tertiaryColor: c.group, tertiaryBorderColor: c.groupEdge, tertiaryTextColor: c.text,
      lineColor: c.line, textColor: c.text, titleColor: c.text, defaultLinkColor: c.line,
      mainBkg: c.node, nodeBorder: c.edge, nodeTextColor: c.text,
      clusterBkg: c.group, clusterBorder: c.groupEdge, edgeLabelBackground: c.ground,
      noteBkgColor: c.note, noteBorderColor: c.noteEdge, noteTextColor: c.text,
      errorBkgColor: c.group, errorTextColor: c.text,
      // Sequence diagrams.
      actorBkg: c.node, actorBorder: c.edge, actorTextColor: c.text, actorLineColor: c.groupEdge,
      signalColor: c.line, signalTextColor: c.text, sequenceNumberColor: c.ground,
      labelBoxBkgColor: c.group, labelBoxBorderColor: c.edge, labelTextColor: c.text, loopTextColor: c.soft,
      activationBkgColor: c.edge, activationBorderColor: c.edge,
      // Tables of fields.
      attributeBackgroundColorOdd: c.node, attributeBackgroundColorEven: c.group,
      relationColor: c.line, relationLabelBackground: c.ground, relationLabelColor: c.text,
      personBkg: c.node, personBorder: c.edge,
      // Charts, mind maps, branches.
      cScale: repeat(full, 12), cScaleInv: repeat(c.accents, 12), cScaleLabel: repeat([c.text], 12),
      seriesColorArray: repeat(full, 12), plotColorArray: repeat(c.accents, 12),
      git: repeat(c.accents, 8), gitBranchLabel: repeat([c.dark ? '#101010' : '#ffffff'], 8),
      pieTitleTextColor: c.text, pieSectionTextColor: c.text, pieLegendTextColor: c.text,
      pieStrokeColor: c.ground, pieOuterStrokeColor: c.ground, pieOpacity: 1,
      pieTitleTextSize: '16px', pieSectionTextSize: '13px', pieLegendTextSize: '13px',
      // Plans.
      gridColor: c.groupEdge, sectionBkgColor: c.group, sectionBkgColor2: c.group, altSectionBkgColor: c.ground,
      taskBkgColor: wash[0], taskBorderColor: c.accents[0], taskTextColor: c.text, taskTextDarkColor: c.text,
      taskTextLightColor: c.text, taskTextOutsideColor: c.text, taskTextClickableColor: c.accents[0],
      activeTaskBkgColor: full[0], activeTaskBorderColor: c.accents[0], doneTaskBkgColor: c.node, doneTaskBorderColor: c.edge,
      critBkgColor: mix(c.node, urgent, 0.3), critBorderColor: urgent, todayLineColor: urgent,
      // The rarer kinds.
      quadrant1Fill: wash[1], quadrant2Fill: wash[0], quadrant3Fill: c.group, quadrant4Fill: wash[2],
      quadrantPointFill: c.accents[0], quadrantPointTextFill: c.text, quadrantTitleFill: c.text,
      quadrantXAxisTextFill: c.soft, quadrantYAxisTextFill: c.soft,
      quadrantInternalBorderStrokeFill: c.groupEdge, quadrantExternalBorderStrokeFill: c.edge,
      packetStartByteColor: c.soft, packetEndByteColor: c.soft, packetLabelColor: c.text, packetTitleColor: c.text,
      packetBlockStrokeColor: c.edge, packetBlockFillColor: c.node,
      radarGraticuleColor: c.edge, radarGraticuleOpacity: 0.22, radarAxisColor: c.line,
      faceColor: c.dark ? '#e8d9a8' : '#fff8dc',
    },
  }
}

let current = ''

/** Draws one diagram, and hands over the drawing or why there is none. */
export async function draw(code: string, colours: string, font: string): Promise<Drawn> {
  try {
    const wanted = colours + font
    if (wanted !== current) {
      mermaid.initialize(settings(JSON.parse(colours), JSON.parse(font)) as never)
      current = wanted
    }
    return { svg: (await mermaid.render('diagram', code)).svg }
  } catch (error) {
    const { shortMessage, message, line } = error as { shortMessage?: string; message?: string; line?: number }
    return { problem: shortMessage || message || String(error), line: typeof line === 'number' && line > 0 ? line : undefined }
  }
}

;(globalThis as Record<string, unknown>).agentmanDiagram = (code: string, colours: string, font: string, done: (reply: string) => void) => {
  void draw(code, colours, font).then((drawn) => done(JSON.stringify(drawn)))
}
